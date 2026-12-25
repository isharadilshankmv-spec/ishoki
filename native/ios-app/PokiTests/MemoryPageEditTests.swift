import PokiCore
import XCTest
@testable import Poki

@MainActor
final class MemoryPageEditTests: XCTestCase {
    func testUnlockedNoteEditCanBeUndoneAndNewerEditsRemainProtected() throws {
        let store = RoutineStore(url: nil)
        let note = try XCTUnwrap(store.remember("Original", by: "Poki"))
        let library = MemoryLibrary(store: store)
        library.edit(note.id, text: "First edit", app: "com.example.app", locked: false)
        let first = try XCTUnwrap(store.changes.first)
        XCTAssertFalse(store.note(note.id)?.isLocked ?? true)
        XCTAssertTrue(store.undo(first.id))
        XCTAssertEqual(store.note(note.id)?.text, "Original")
        library.reload()
        library.edit(note.id, text: "Second edit", app: nil, locked: false)
        let second = try XCTUnwrap(store.changes.first)
        library.edit(note.id, text: "Latest edit", app: nil, locked: false)
        XCTAssertFalse(store.undo(second.id))
        XCTAssertEqual(store.note(note.id)?.text, "Latest edit")
    }

    func testLibraryRejectsStaleEditorDraftAndReloadsLatestPage() {
        let store = RoutineStore(url: nil)
        store.writePage(app: nil, text: "Original", by: "Poki")
        let library = MemoryLibrary(store: store)
        let original = library.pageForEditing(nil)
        store.writePage(app: nil, text: "Background update", by: "Poki")

        XCTAssertFalse(library.savePageEdit(nil, original: original, text: "Owner draft", locked: true))
        XCTAssertEqual(library.pageLines(nil).map(\.text), ["Background update"])
        XCTAssertFalse(library.pageLocked(nil))
    }

    func testLockOnlySavePreservesBackgroundText() {
        let store = RoutineStore(url: nil)
        store.writePage(app: nil, text: "Original", by: "Poki")
        let library = MemoryLibrary(store: store)
        let original = library.pageForEditing(nil)
        store.writePage(app: nil, text: "Background update", by: "Poki")

        XCTAssertTrue(library.savePageEdit(nil, original: original, text: "Original", locked: true))
        XCTAssertEqual(library.pageLines(nil).map(\.text), ["Background update"])
        XCTAssertTrue(library.pageLocked(nil))
    }
}
