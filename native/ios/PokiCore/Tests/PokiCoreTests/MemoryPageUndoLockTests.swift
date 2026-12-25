import XCTest
@testable import PokiCore

final class MemoryPageUndoLockTests: XCTestCase {
    func testUndoingAgentPageEditLocksRestoredPageAgainstRepeatWrites() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("memory.json")
        let store = SkillStore(url: url)
        store.writePage(app: "com.example.app", text: "Original", by: "Poki")
        store.writePage(app: "com.example.app", text: "Unwanted edit", by: "Dream")
        let change = try XCTUnwrap(store.changes.first)
        XCTAssertTrue(store.undo(change.id))
        let reopened = SkillStore(url: url)
        XCTAssertEqual(reopened.page("com.example.app")?.text, "Original")
        XCTAssertTrue(reopened.page("com.example.app")?.isLocked ?? false)
        XCTAssertEqual(reopened.writePage(app: "com.example.app", text: "Unwanted again", by: "Dream"), .locked)
        XCTAssertEqual(reopened.page("com.example.app")?.text, "Original")
        reopened.writePage(app: "com.example.app", text: "Owner choice", by: SkillStore.owner)
        XCTAssertEqual(reopened.page("com.example.app")?.text, "Owner choice")
    }

    func testConsecutiveAgentEditsCanBeUndoneWhileProtectionStaysOn() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("memory.json")
        let store = SkillStore(url: url)
        store.writePage(app: nil, text: "Original", by: "Poki")
        store.writePage(app: nil, text: "First edit", by: "Poki")
        let first = try XCTUnwrap(store.changes.first)
        store.writePage(app: nil, text: "Second edit", by: "Dream")
        let second = try XCTUnwrap(store.changes.first)
        XCTAssertTrue(store.undo(second.id))
        let reopened = SkillStore(url: url)
        XCTAssertEqual(reopened.writePage(app: nil, text: "Automatic", by: "Poki"), .locked)
        XCTAssertTrue(reopened.undo(first.id))
        XCTAssertEqual(reopened.page(nil)?.text, "Original")
        XCTAssertTrue(reopened.page(nil)?.isLocked ?? false)
    }

    func testUndoOwnerPageEditPreservesOriginalUnlockedState() throws {
        let store = SkillStore(url: nil)
        store.writePage(app: nil, text: "Original", by: "Poki")
        store.writePage(app: nil, text: "Owner edit", by: SkillStore.owner)
        XCTAssertTrue(store.undo(try XCTUnwrap(store.changes.first?.id)))
        XCTAssertFalse(store.page(nil)?.isLocked ?? true)
    }
}
