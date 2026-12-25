import Foundation
import PokiCore
import XCTest
@testable import Poki

@MainActor
final class ChatRevisionCacheTests: XCTestCase {
    func testDifferentChatModelsWithEqualRevisionsPersistTheirOwnEntries() async throws {
        let isolated = try IsolatedTestStorage(prefix: "chat-revision-cache")
        defer { try? isolated.tearDown() }
        let folder = isolated.pairingDirectory.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = SessionStore(folder: folder, defaults: isolated.defaults)
        await store.waitUntilLoaded()
        defer { store.flush() }
        let monitor = LoopbackMonitor(
            probe: { _, _, _ in ProbeResult(label: "fixture", target: "unused", outcome: "failed") },
            browsePorts: { ([], nil) }, observeNetwork: false
        )
        let app = AppModel(
            launcher: FakeLauncher(), pairer: FakePairing(), automation: FakeAutomation(),
            transport: URLSessionTransport(), requiresDiskImageCheck: false,
            storage: isolated.storage, loopback: monitor, prepareDiskImageOnLaunch: false
        )
        let first = ChatModel(app: app, store: store)
        let second = ChatModel(app: app, store: store)
        let now = Date()
        let original = SavedSession(id: "same-conversation", kind: .poki, title: "Fixture question",
            started: now, updated: now, live: false, outcome: nil,
            entries: [ChatEntry(.you("Fixture question", delivered: true)), ChatEntry(.poki("Earlier reply"))], calls: [])
        first.restore(original)
        var newer = original
        newer.entries.append(ChatEntry(.poki("Newer reply from the second model")))
        second.restore(newer)

        XCTAssertEqual(first.entriesRevision, second.entriesRevision, "The counters belong to separate models")
        XCTAssertEqual(second.entries, newer.entries)
        XCTAssertEqual(store.session(original.id)?.entries, newer.entries,
                       "A revision from another model must not suppress this model's save")
        store.flush()
        let reopened = SessionStore(folder: folder, defaults: isolated.defaults)
        await reopened.waitUntilLoaded()
        XCTAssertEqual(reopened.session(original.id)?.entries.map(\.kind), newer.entries.map(\.kind))
    }
}
