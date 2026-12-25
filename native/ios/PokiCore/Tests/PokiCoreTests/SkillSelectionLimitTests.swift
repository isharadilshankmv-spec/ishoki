import XCTest
@testable import PokiCore

final class SkillSelectionLimitTests: XCTestCase {
    private func skill(_ name: String) -> Skill {
        Skill(name: name, description: "Original", app: nil, steps: [], params: [:], expect: [], read: [],
              runs: 0, ok: 0, failuresInARow: 0, lastStop: nil, lastMs: nil, savedBy: "Poki", created: Date(), updated: Date())
    }
    func testNegativeLimitOmitsSkillsWithoutDroppingMemory() {
        let store = SkillStore(url: nil)
        store.save(skill("Relevant task"))
        store.remember("Relevant preference", by: "Poki")
        XCTAssertTrue(store.matchingSkills(for: "Relevant task", limit: -1).isEmpty)
        let brief = store.taskBrief(for: "Relevant task", apps: [], limit: -1)
        XCTAssertFalse(brief.text.contains("Saved skills"))
        XCTAssertEqual(brief.notes.map(\.text), ["Relevant preference"])
        XCTAssertEqual(store.matchingSkills(for: "Relevant task", limit: 1).count, 1)
    }
}
