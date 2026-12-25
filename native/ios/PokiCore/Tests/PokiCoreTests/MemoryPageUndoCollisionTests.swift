import XCTest
@testable import PokiCore

final class MemoryPageUndoCollisionTests: XCTestCase {
    func testPageUndoRefusesAnIDReusedByAnotherPageAndCanBeRetried() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("memory.json")
        let store = SkillStore(url: url)
        store.writePage(app: "com.example.first", text: "Original fact", by: SkillStore.owner)
        let original = try XCTUnwrap(store.page("com.example.first")?.lines.first)
        store.writePage(app: "com.example.first", text: "", by: SkillStore.owner)
        let change = try XCTUnwrap(store.changes.first)
        let backup = """
        {"schema":"poki.agent-backup/2","skills":[],"runs":[],"notes":[
        {"id":"\(original.id)","text":"Another fact","by":"Poki","at":"2026-11-01T10:00:00Z","app":"com.example.second"}]}
        """
        try store.importData(Data(backup.utf8), by: SkillStore.owner)
        let reopened = SkillStore(url: url)
        XCTAssertFalse(reopened.undo(change.id))
        XCTAssertNil(reopened.page("com.example.first"))
        XCTAssertEqual(reopened.page("com.example.second")?.text, "Another fact")
        XCTAssertNotEqual(reopened.changes.first { $0.id == change.id }?.undone, true)
        XCTAssertEqual(Set(reopened.notes.map(\.id)).count, reopened.notes.count)

        XCTAssertTrue(reopened.forgetNote(original.id))
        XCTAssertTrue(reopened.undo(change.id), "A rejected undo remains available")
        XCTAssertEqual(reopened.page("com.example.first")?.lines.first?.id, original.id)
        XCTAssertEqual(SkillStore(url: url).page("com.example.first")?.text, "Original fact")
    }
}
