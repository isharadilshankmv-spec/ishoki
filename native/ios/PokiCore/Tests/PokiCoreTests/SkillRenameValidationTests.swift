import XCTest
@testable import PokiCore

final class SkillRenameValidationTests: XCTestCase {
    func testBlankRenameLeavesSkillAndHistoryUntouched() throws {
        let store = SkillStore(url: nil)
        let skill = Skill(name: "Original", description: "A skill", app: nil, steps: [], params: [:], expect: [], read: [],
                          runs: 0, ok: 0, failuresInARow: 0, lastStop: nil, lastMs: nil,
                          savedBy: SkillStore.owner, created: Date(), updated: Date())
        for name in ["", "   ", "\n\t"] {
            store.clearAll()
            XCTAssertTrue(store.save(skill))
            let history = store.changes
            XCTAssertFalse(store.rename("Original", to: name))
            XCTAssertEqual(store.skills.map(\.name), ["Original"])
            XCTAssertEqual(store.changes, history)
        }
        XCTAssertTrue(store.rename("Original", to: "New name"))
        XCTAssertNotNil(store.skill(named: "New name"))
    }
}
