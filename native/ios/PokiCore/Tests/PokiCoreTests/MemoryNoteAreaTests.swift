import XCTest
@testable import PokiCore

final class MemoryNoteAreaTests: XCTestCase {
    func testIdenticalFactsCanBelongToDifferentPagesAndSameAreaStillDeduplicates() throws {
        let store = SkillStore(url: nil)
        let first = try XCTUnwrap(store.remember("Use compact view", by: "Poki", app: "com.example.first"))
        let second = try XCTUnwrap(store.remember("Use compact view", by: "Poki", app: "com.example.second"))
        let general = try XCTUnwrap(store.remember("Use compact view", by: "Poki"))
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertNotEqual(general.id, first.id)
        XCTAssertEqual(store.remember("USE COMPACT VIEW", by: "Poki", app: "COM.EXAMPLE.FIRST")?.id, first.id)
        XCTAssertEqual(store.page("com.example.second")?.text, "Use compact view")
        XCTAssertEqual(store.page(nil)?.text, "Use compact view")
        XCTAssertEqual(store.taskBrief(for: "Use view", apps: ["com.example.second"]).notes.count, 2)
    }

    func testUndoForgottenFactOnlyConflictsWithTheSameArea() throws {
        let store = SkillStore(url: nil)
        let note = try XCTUnwrap(store.remember("Use compact view", by: "Poki", app: "com.example.first"))
        XCTAssertTrue(store.forgetNote(note.id))
        let change = try XCTUnwrap(store.changes.first)
        store.writePage(app: "com.example.second", text: "Use compact view", by: "Poki")
        XCTAssertTrue(store.undo(change.id))
        XCTAssertEqual(store.page("com.example.first")?.text, "Use compact view")
        XCTAssertEqual(store.page("com.example.second")?.text, "Use compact view")
    }

    func testImportPreservesTheSameFactInDifferentAreasAcrossReload() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("memory.json")
        let store = SkillStore(url: url)
        store.remember("Use compact view", by: "Poki", app: "com.example.first")
        let source = SkillStore(url: nil)
        source.writePage(app: "com.example.second", text: "Use compact view", by: "Poki")
        source.writePage(app: nil, text: "Use compact view", by: "Poki")
        try store.importData(source.exportData(), by: SkillStore.owner)
        try store.importData(source.exportData(), by: SkillStore.owner)
        let reopened = SkillStore(url: url)
        XCTAssertEqual(reopened.notes.count, 3)
        XCTAssertEqual(reopened.page("com.example.second")?.text, "Use compact view")
        XCTAssertEqual(reopened.page(nil)?.text, "Use compact view")
    }
}
