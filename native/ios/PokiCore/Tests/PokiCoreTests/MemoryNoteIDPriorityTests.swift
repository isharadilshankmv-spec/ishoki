import XCTest
@testable import PokiCore

final class MemoryNoteIDPriorityTests: XCTestCase {
    func testIDWinsOverMatchingTextForLookupAndForget() throws {
        let store = SkillStore(url: nil)
        let backup = #"{"schema":"poki.agent-backup/2","notes":[{"id":"other","text":"target","by":"Poki","at":"2026-11-01T10:00:00Z"},{"id":"target","text":"Actual target","by":"Poki","at":"2026-11-01T10:00:00Z"}]}"#
        try store.importData(Data(backup.utf8), by: SkillStore.owner)
        XCTAssertEqual(store.note("target")?.text, "Actual target")
        XCTAssertTrue(store.forgetNote("target"))
        XCTAssertNil(store.notes.first { $0.id == "target" })
        XCTAssertEqual(store.note("other")?.text, "target")
    }
}
