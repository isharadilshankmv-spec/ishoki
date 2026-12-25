import XCTest
@testable import PokiCore

final class SkillBlankSaveTests: XCTestCase {
    private func skill(_ name: String) -> Skill {
        Skill(name: name, description: "Original", app: nil, steps: [], params: [:], expect: [], read: [],
              runs: 0, ok: 0, failuresInARow: 0, lastStop: nil, lastMs: nil, savedBy: "Poki", created: Date(), updated: Date())
    }
    func testDirectSaveRejectsBlankNamesWithoutLogging() {
        let store = SkillStore(url: nil)
        for name in ["", "  ", "\n\t"] {
            XCTAssertFalse(store.save(skill(name)))
        }
        XCTAssertTrue(store.skills.isEmpty)
        XCTAssertTrue(store.changes.isEmpty)
        XCTAssertTrue(store.save(skill("Valid")))
    }
}
