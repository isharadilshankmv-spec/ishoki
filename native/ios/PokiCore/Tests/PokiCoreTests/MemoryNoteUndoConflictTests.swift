import XCTest
@testable import PokiCore

final class MemoryNoteUndoConflictTests: XCTestCase {
    func testUndoAdditionPreservesALaterOwnerEditAndCanBeRetried() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("memory.json")
        let store = SkillStore(url: url)
        let note = try XCTUnwrap(store.remember("Original", by: "Poki"))
        let added = try XCTUnwrap(store.changes.first)
        store.editNote(note.id, text: note.text, app: .some("com.example.app"))
        let edited = try XCTUnwrap(store.changes.first)
        let reopened = SkillStore(url: url)
        let latest = reopened.note(note.id)
        XCTAssertFalse(reopened.undo(added.id))
        XCTAssertEqual(reopened.note(note.id), latest, "Even an app/lock-only edit is protected")
        XCTAssertNotEqual(reopened.changes.first { $0.id == added.id }?.undone, true)
        XCTAssertTrue(reopened.undo(edited.id))
        XCTAssertTrue(reopened.undo(added.id))
        XCTAssertNil(SkillStore(url: url).note(note.id))
    }

    func testCompletedUnlockedEditIsUndoableAfterReload() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("memory.json")
        let store = SkillStore(url: url)
        let note = try XCTUnwrap(store.remember("Original", by: "Poki"))
        store.editNote(note.id, text: "Owner edit", app: .some("com.example.app"), locked: false)
        let edited = try XCTUnwrap(store.changes.first)
        let reopenedEdit = SkillStore(url: url)
        XCTAssertTrue(reopenedEdit.undo(edited.id))
        XCTAssertEqual(reopenedEdit.note(note.id)?.text, "Original")
        XCTAssertTrue(store.undo(edited.id))
        XCTAssertEqual(store.note(note.id)?.text, "Original")
        let reopened = SkillStore(url: url)
        XCTAssertEqual(reopened.note(note.id)?.text, "Original")
    }

    func testUndoEarlierEditDoesNotReplaceALaterEdit() throws {
        let store = SkillStore(url: nil)
        let note = try XCTUnwrap(store.remember("Original", by: "Poki"))
        store.editNote(note.id, text: "Earlier edit")
        let earlier = try XCTUnwrap(store.changes.first)
        store.editNote(note.id, text: "Latest edit")
        let latestChange = try XCTUnwrap(store.changes.first)
        let latest = store.note(note.id)
        XCTAssertFalse(store.undo(earlier.id))
        XCTAssertEqual(store.note(note.id), latest)
        XCTAssertNotEqual(store.changes.first { $0.id == earlier.id }?.undone, true)
        XCTAssertTrue(store.undo(latestChange.id))
        XCTAssertTrue(store.undo(earlier.id))
        XCTAssertEqual(store.note(note.id)?.text, "Original")
    }
}
