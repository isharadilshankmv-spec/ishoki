import XCTest
@testable import PokiCore

final class MemoryBriefBudgetTests: XCTestCase {
    func testPageHeadingsAndSummariesCountAgainstTheBriefBudget() {
        let store = SkillStore(url: nil)
        let apps = (0..<12).map { "com.example.application\($0)" }
        for (index, app) in apps.enumerated() {
            store.writePage(app: app, text: "Fact \(index): " + String(repeating: "x", count: 290), summary: String(repeating: "s", count: 160), by: "Poki")
        }
        let brief = store.taskBrief(for: "Read saved preferences", apps: apps)
        XCTAssertLessThanOrEqual(brief.text.count, SkillStore.maxBriefLength)
        XCTAssertFalse(brief.notes.isEmpty)
        let rendered = Set(brief.text.components(separatedBy: "\n"))
        for note in store.notes {
            XCTAssertEqual(rendered.contains("- [\(note.id)] \(note.text)"), brief.notes.contains { $0.id == note.id })
        }
    }

    func testOtherPageIndexFitsWithoutCuttingAnEntry() {
        let store = SkillStore(url: nil)
        for index in 0..<12 {
            store.writePage(app: "com.example.\(index)." + String(repeating: "a", count: 500), text: "Fact \(index)", summary: String(repeating: "s", count: 160), by: "Poki")
        }
        let brief = store.taskBrief(for: "Unrelated task", apps: ["com.other.app"])
        XCTAssertLessThanOrEqual(brief.text.count, SkillStore.maxBriefLength)
        XCTAssertTrue(brief.notes.isEmpty)
        XCTAssertTrue(brief.text.contains("Other memory pages"))
        let header = "Other memory pages (skills {action: \"page\", app} reads one): "
        let entries = String(brief.text.dropFirst(header.count)).components(separatedBy: "; ")
        let expected = Set(store.pages.map { "\($0.title) (\($0.summary!))" })
        XCTAssertTrue(entries.allSatisfy { expected.contains($0) }, "Index entries remain whole")
    }
}
