import XCTest
@testable import PokiCore

final class MemoryBlankEditTests: XCTestCase {
    func testBlankEditDoesNotEraseOrMoveTheNote() throws {
        let store = SkillStore(url: nil)
        let note = try XCTUnwrap(store.remember("Keep this fact", by: "Poki", app: "com.example.first"))
        let history = store.changes
        for text in ["", " \n\t"] {
            store.editNote(note.id, text: text, app: .some("com.example.other"))
            XCTAssertEqual(store.note(note.id), note)
            XCTAssertEqual(store.changes, history)
        }
        store.editNote(note.id, text: "Updated", app: .some(nil))
        XCTAssertEqual(store.page(nil)?.text, "Updated")
    }
}
