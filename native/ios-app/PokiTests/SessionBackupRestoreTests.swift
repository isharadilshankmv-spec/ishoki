import XCTest
import PokiCore
@testable import Poki

/// Imported backups never restore a running task engine. Keep interrupted
/// conversations resumable without inventing a successful task outcome.
@MainActor
final class SessionBackupRestoreTests: XCTestCase {
    private var folder: URL!
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() async throws {
        suite = "SessionBackupRestoreTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        defaults.set(true, forKey: SessionStore.archivedEarlierKey)
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        defaults.removePersistentDomain(forName: suite)
    }

    private func backup(_ session: SavedSession) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(session)
    }

    private func session(live: Bool, hasCard: Bool = true, offset: TimeInterval = 0) -> SavedSession {
        let time = Date(timeIntervalSince1970: 1_800_000_000 + offset)
        var request = ChatEntry(.you("Review the saved task", delivered: true))
        request.at = time
        var card = ChatEntry(.plan([]))
        card.at = time
        card.ended = live ? nil : time
        var receipt = ChatEntry(.step("Earlier action was confirmed", ok: true))
        receipt.at = time
        return SavedSession(id: "restored", kind: .poki, client: nil, title: "Saved task",
                            started: time, updated: time, live: live, outcome: live ? nil : .done,
                            entries: hasCard ? [request, card, receipt] : [request, receipt], calls: [])
    }

    func testLiveBackupBecomesInterruptedAndResumableAfterReload() throws {
        let original = session(live: true)
        let store = SessionStore(folder: folder, defaults: defaults)
        defer { store.flush() }
        try store.restore(backup(original))
        let restored = try XCTUnwrap(store.session(original.id))
        XCTAssertFalse(restored.live)
        XCTAssertEqual(restored.outcome, .interrupted)
        XCTAssertEqual(restored.updated, original.updated)
        XCTAssertEqual(restored.entries[1].id, original.entries[1].id)
        XCTAssertEqual(restored.entries[1].ended, original.updated)
        XCTAssertEqual(restored.entries[1].interrupted, true)
        XCTAssertEqual(restored.entries[2], original.entries[2], "Keep the original action evidence")

        store.flush()
        let reopened = SessionStore(folder: folder, defaults: defaults)
        let persisted = try XCTUnwrap(reopened.session(original.id))
        XCTAssertEqual(persisted, restored)
        switch ChatContinuation.resolve("continue", current: original.id, choices: nil, sessions: reopened.sessions) {
        case .resume(let selected): XCTAssertEqual(selected.id, original.id)
        default: XCTFail("A restored interrupted task must remain resumable")
        }
    }

    func testMissingTaskCardIsAddedOnlyOnceOnBackupImport() throws {
        let original = session(live: true, hasCard: false)
        let store = SessionStore(folder: folder, defaults: defaults)
        defer { store.flush() }
        let data = try backup(original)
        try store.restore(data)
        let restored = try XCTUnwrap(store.session(original.id))
        XCTAssertEqual(restored.entries.count, original.entries.count + 1)
        guard restored.entries.indices.contains(1), case .plan = restored.entries[1].kind else {
            return XCTFail("Expected an interrupted task card")
        }
        XCTAssertEqual(restored.entries[1].interrupted, true)
        try store.restore(data)
        XCTAssertEqual(store.session(original.id), restored, "The same backup must not replace the task card")
    }

    func testInvalidBackupBatchDoesNotRestoreAnyConversation() throws {
        let store = SessionStore(folder: folder, defaults: defaults)
        let valid = try JSON.parse(String(decoding: backup(session(live: true)), as: UTF8.self))
        var invalid = session(live: true)
        invalid.id = "../outside"
        let malformed = try JSON.parse(String(decoding: backup(invalid), as: UTF8.self))
        XCTAssertThrowsError(try store.restoreBackupSessions(["sessions": .array([valid, malformed])]))
        XCTAssertTrue(store.sessions.isEmpty, "Validate the entire batch before writing any conversation")
    }

    func testAgentMemoryImportDoesNotRestoreAppOwnedExtras() throws {
        let source = RoutineStore(url: nil)
        let encoded = try JSON.parse(String(decoding: backup(session(live: true)), as: UTF8.self))
        source.extrasProvider = { ["sessions": .array([encoded])] }
        let data = try source.exportData(includeExtras: true)
        let target = RoutineStore(url: nil)
        target.extrasRestorer = { _ in XCTFail("An external memory import must not restore conversation extras") }
        let result = try target.importData(data, by: "an MCP client")
        XCTAssertFalse(result.contains("saved sessions"))
    }

    func testNewerBackupCannotReplaceAnActiveLocalConversation() throws {
        let store = SessionStore(folder: folder, defaults: defaults)
        defer { store.flush() }
        // Voice save is a production path that creates a genuinely live row
        // without starting a microphone, network connection or model.
        let id = "active-local-conversation"
        store.save(voice: id, started: Date(),
                   lines: [VoiceLine(role: .you, text: "Local synthetic conversation")], live: true)
        let active = try XCTUnwrap(store.session(id))
        XCTAssertTrue(active.live)
        var incoming = session(live: false)
        incoming.id = id
        incoming.updated = active.updated.addingTimeInterval(60)
        let data = try backup(incoming)
        try store.restore(data)
        XCTAssertEqual(store.session(id), active, "A newer imported copy must not replace a live local conversation")
        let encoded = try JSON.parse(String(decoding: data, as: UTF8.self))
        _ = try store.restoreBackupSessions(["sessions": .array([encoded])])
        XCTAssertEqual(store.session(id), active, "The owner import must preserve the same live row")
    }

    func testInvalidOwnerExtrasLeaveBothMemoryAndSessionsUnchanged() async throws {
        let store = SessionStore(folder: folder, defaults: defaults)
        defer { store.flush() }
        let target = RoutineStore(url: nil)
        _ = target.remember("Existing synthetic memory", by: "owner")
        let originalNotes = target.notes
        let original = session(live: false)
        try store.restore(backup(original))
        let originalSessions = store.sessions
        let source = RoutineStore(url: nil)
        _ = source.remember("Incoming synthetic memory must not be merged", by: "owner")
        var valid = session(live: true)
        valid.id = "valid-incoming"
        let encoded = try JSON.parse(String(decoding: backup(valid), as: UTF8.self))
        // A scalar is not a SavedSession. Place it after a valid record to
        // prove decoding rejects the whole batch before either store changes.
        source.extrasProvider = { ["sessions": .array([encoded, .string("invalid session")])] }
        let file = folder.appendingPathComponent("malformed-owner-backup.json")
        try source.exportData(includeExtras: true).write(to: file)
        let library = MemoryLibrary(store: target, sessionStore: store)
        await library.importFile(file)
        XCTAssertTrue(library.message?.contains("could not be imported") == true)
        XCTAssertEqual(target.notes, originalNotes)
        XCTAssertEqual(store.sessions, originalSessions)
        store.flush()
        let reopened = SessionStore(folder: folder, defaults: defaults)
        XCTAssertEqual(reopened.sessions, originalSessions)
    }

    func testOwnerImportReportsFailedSessionWriteAndRetriesWithoutDuplicatingMemory() async throws {
        let sessionsFolder = folder.appendingPathComponent("Sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionsFolder, withIntermediateDirectories: false)
        let store = SessionStore(folder: sessionsFolder, defaults: defaults)
        let original = session(live: true)
        var second = session(live: false)
        second.id = "unblocked-import"
        let blocked = sessionsFolder.appendingPathComponent(original.id + ".json")
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)
        defer { store.flush() }

        let source = RoutineStore(url: nil)
        _ = source.remember("Incoming synthetic memory", by: "owner")
        let encoded = try JSON.parse(String(decoding: backup(original), as: UTF8.self))
        let encodedSecond = try JSON.parse(String(decoding: backup(second), as: UTF8.self))
        source.extrasProvider = { ["sessions": .array([encoded, encodedSecond])] }
        let file = folder.appendingPathComponent("write-failure-owner-backup.json")
        try source.exportData(includeExtras: true).write(to: file)
        let target = RoutineStore(url: nil)
        _ = target.remember("Existing synthetic memory", by: "owner")
        let prior = target.notes
        let library = MemoryLibrary(store: target, sessionStore: store)
        await library.importFile(file)

        XCTAssertTrue(library.message?.contains("could not be imported") == true,
                      "An incomplete session write must not report successful import")
        XCTAssertEqual(target.notes, prior, "Memory merging must not proceed after the session write fails")
        let restored = try XCTUnwrap(store.session(original.id))
        XCTAssertEqual(restored.outcome, .interrupted)
        let partial = SessionStore(folder: sessionsFolder, defaults: defaults)
        XCTAssertNil(partial.session(original.id))
        XCTAssertEqual(partial.session(second.id), second, "A different successful write is not rolled back")

        try FileManager.default.removeItem(at: blocked)
        await library.importFile(file)
        XCTAssertTrue(library.message?.contains("saved sessions") == true)
        let reopened = SessionStore(folder: sessionsFolder, defaults: defaults)
        XCTAssertEqual(reopened.session(original.id), restored, "Identical backup retry must preserve the task card")
        XCTAssertEqual(reopened.session(second.id), second)
        XCTAssertEqual(store.sessions.count, 2)
        XCTAssertEqual(Set(target.notes.map(\.text)), ["Existing synthetic memory", "Incoming synthetic memory"])
        XCTAssertEqual(target.notes.count, 2)

        await library.importFile(file)
        XCTAssertEqual(store.sessions.count, 2)
        XCTAssertEqual(store.session(original.id), restored)
        XCTAssertEqual(target.notes.count, 2)
    }

    func testOwnerImportDoesNotRetryUnrelatedOrProtectedLiveSessionWrites() async throws {
        let store = SessionStore(folder: folder, defaults: defaults)
        defer { store.flush() }
        var other = session(live: false)
        other.id = "unrelated-local"
        let otherURL = folder.appendingPathComponent(other.id + ".json")
        let liveID = "protected-live"
        let liveURL = folder.appendingPathComponent(liveID + ".json")
        for url in [otherURL, liveURL] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        }
        try store.restore(backup(other))
        store.save(voice: liveID, started: Date(),
                   lines: [VoiceLine(role: .you, text: "Local synthetic conversation")], live: true)
        let active = try XCTUnwrap(store.session(liveID))
        store.flush()
        for url in [otherURL, liveURL] { try FileManager.default.removeItem(at: url) }

        let original = session(live: true)
        var protectedBackup = session(live: false)
        protectedBackup.id = liveID
        protectedBackup.updated = active.updated.addingTimeInterval(60)
        let first = try JSON.parse(String(decoding: backup(original), as: UTF8.self))
        let second = try JSON.parse(String(decoding: backup(protectedBackup), as: UTF8.self))
        let source = RoutineStore(url: nil)
        source.extrasProvider = { ["sessions": .array([first, second])] }
        let file = folder.appendingPathComponent("scoped-owner-backup.json")
        try source.exportData(includeExtras: true).write(to: file)
        let library = MemoryLibrary(store: RoutineStore(url: nil), sessionStore: store)
        await library.importFile(file)

        XCTAssertTrue(library.message?.contains("saved sessions") == true)
        XCTAssertEqual(store.session(liveID), active)
        XCTAssertNotNil(SessionStore(folder: folder, defaults: defaults).session(original.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: otherURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: liveURL.path))

        store.flush()
        XCTAssertTrue(FileManager.default.fileExists(atPath: otherURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: liveURL.path))
    }

    func testCompletedLocalCopyWinsOverOlderLiveBackup() throws {
        let store = SessionStore(folder: folder, defaults: defaults)
        defer { store.flush() }
        let completed = session(live: false, offset: 60)
        try store.restore(backup(completed))
        try store.restore(backup(session(live: true)))
        XCTAssertEqual(store.session(completed.id), completed)
    }
}
