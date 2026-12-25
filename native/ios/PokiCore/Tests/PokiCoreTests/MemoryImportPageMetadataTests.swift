import XCTest
@testable import PokiCore

final class MemoryImportPageMetadataTests: XCTestCase {
    func testOwnerImportRestoresMetadataForNewPagesAcrossReload() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = SkillStore(url: nil)
        source.writePage(app: "com.example.app", text: "App fact", summary: "Useful summary", by: "Poki")
        source.setPageLocked("com.example.app", true)
        source.writePage(app: nil, text: "", summary: "Summary without facts", by: SkillStore.owner)
        let url = directory.appendingPathComponent("memory.json")
        let store = SkillStore(url: url)
        try store.importData(source.exportData(), by: SkillStore.owner)
        let reopened = SkillStore(url: url)
        XCTAssertEqual(reopened.page("com.example.app")?.summary, "Useful summary")
        XCTAssertTrue(reopened.page("com.example.app")?.isLocked ?? false)
        XCTAssertEqual(reopened.page("com.example.app")?.text, "App fact")
        XCTAssertEqual(reopened.page(nil)?.summary, "Summary without facts")
        XCTAssertEqual(reopened.writePage(app: "com.example.app", text: "Rejected", by: "Poki"), .locked)
    }

    func testRestoredLockedPageLinesAreNotTrimmedAtCapacity() throws {
        let source = SkillStore(url: nil)
        source.writePage(app: "com.example.app", text: "Protected imported fact", by: "Poki")
        source.setPageLocked("com.example.app", true)
        let store = SkillStore(url: nil)
        for i in 0..<SkillStore.maxNotes { store.remember("Locked \(i)", by: "Poki", locked: true) }
        try store.importData(source.exportData(), by: SkillStore.owner)
        XCTAssertEqual(store.page("com.example.app")?.text, "Protected imported fact")
        XCTAssertEqual(store.notes.count, SkillStore.maxNotes + 1)
    }

    func testAgentImportCannotBringOwnerPageLocksOrReplaceExistingMetadata() throws {
        let source = SkillStore(url: nil)
        source.writePage(app: "com.example.app", text: "New fact", summary: "Incoming", by: "Poki")
        source.setPageLocked("com.example.app", true)
        let agent = SkillStore(url: nil)
        try agent.importData(source.exportData(), by: "Poki")
        XCTAssertFalse(agent.page("com.example.app")?.isLocked ?? true)
        let owner = SkillStore(url: nil)
        owner.writePage(app: "com.example.app", text: "Local fact", summary: "Local summary", by: "Poki")
        try owner.importData(source.exportData(), by: SkillStore.owner)
        XCTAssertEqual(owner.page("com.example.app")?.summary, "Local summary")
        XCTAssertFalse(owner.page("com.example.app")?.isLocked ?? true)
    }
}
