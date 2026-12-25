import XCTest
@testable import PokiCore

final class MemoryNormalizationTests: XCTestCase {
    func testPageDeduplicatesTheTextActuallyStored() throws {
        let store = SkillStore(url: nil)
        let prefix = String(repeating: "🙂", count: SkillStore.maxNoteLength)
        store.writePage(app: nil, text: "- \(prefix) first ending\n* \(prefix) second ending\nDistinct line", by: "Poki")
        let page = try XCTUnwrap(store.page(nil))
        XCTAssertEqual(page.lines.map(\.text), [prefix, "Distinct line"])
    }

    func testPageRewriteKeepsOneCopyOfAnExistingLockedLineAfterReload() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("memory.json")
        let store = SkillStore(url: url)
        let prefix = String(repeating: "A", count: SkillStore.maxNoteLength)
        store.writePage(app: "test.app", text: prefix, by: SkillStore.owner)
        let original = try XCTUnwrap(SkillStore(url: url).page("test.app"))
        let line = try XCTUnwrap(original.lines.first)
        XCTAssertTrue(line.isLocked)

        store.writePage(app: "test.app", text: "\(prefix) first ending\n\(prefix.lowercased()) second ending", by: "Poki")
        let change = try XCTUnwrap(store.changes.first)
        let reopened = SkillStore(url: url)
        let saved = try XCTUnwrap(reopened.page("test.app"))
        XCTAssertEqual(saved.lines, [line])
        XCTAssertEqual(Set(saved.lines.map(\.id)).count, saved.lines.count)
        XCTAssertTrue(reopened.undo(change.id))
        let restored = try XCTUnwrap(reopened.page("test.app"))
        XCTAssertEqual(restored.app, original.app)
        XCTAssertEqual(restored.lines, original.lines)
        XCTAssertEqual(restored.summary, original.summary)
    }

    func testPageUsesTheSameCaseComparisonAsExistingLineLookup() throws {
        let store = SkillStore(url: nil)
        store.writePage(app: nil, text: "Straße", by: SkillStore.owner)
        let original = try XCTUnwrap(store.page(nil)?.lines.first)

        store.writePage(app: nil, text: "Straße\nSTRASSE", by: "Poki")
        XCTAssertEqual(store.page(nil)?.lines, [original])
    }

    func testRememberReusesTheStoredPrefixAndKeepsTheOriginalMetadata() throws {
        let store = SkillStore(url: nil)
        let prefix = String(repeating: "é", count: SkillStore.maxNoteLength)
        let original = try XCTUnwrap(store.remember(prefix + " first ending", by: SkillStore.owner, locked: true))
        let duplicate = try XCTUnwrap(store.remember(" \(prefix.uppercased()) second ending\n", by: "Poki"))
        XCTAssertEqual(duplicate, original)
        XCTAssertEqual(store.notes, [original])
        XCTAssertEqual(store.changes.count, 1)
    }
}
