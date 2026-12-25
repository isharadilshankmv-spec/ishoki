import XCTest
@testable import PokiCore

final class SkillEditAtomicityTests: XCTestCase {
    private func skill(_ name: String) -> Skill {
        Skill(name: name, description: "Original", app: nil, steps: [], params: [:], expect: [], read: [],
              runs: 0, ok: 0, failuresInARow: 0, lastStop: nil, lastMs: nil, savedBy: "Poki", created: Date(), updated: Date())
    }
    func testConflictingRenameDoesNotApplyAnyPartOfEdit() async throws {
        let store = SkillStore(url: nil)
        store.save(skill("First"))
        store.save(skill("Second"))
        let before = store.skills
        let history = store.changes
        let (core, _, _) = makeCore(FakeWDA()) { $0.memory = store }
        let result = await core.call("skills", ["action": "edit", "name": "First", "rename": "SECOND", "description": "Changed"])
        XCTAssertTrue(result.isError)
        XCTAssertEqual(store.skills, before)
        XCTAssertEqual(store.changes, history)
    }

    func testCombinedRenameAndEditAreOneUndoableChange() async throws {
        let store = SkillStore(url: nil)
        store.save(skill("First"))
        let count = store.changes.count
        let (core, _, _) = makeCore(FakeWDA()) { $0.memory = store }
        let result = await core.call("skills", ["action": "edit", "name": "First", "rename": "Renamed", "description": "Changed"])
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(store.skill(named: "Renamed")?.description, "Changed")
        XCTAssertEqual(store.changes.count, count + 1)
        XCTAssertTrue(store.undo(try XCTUnwrap(store.changes.first?.id)))
        XCTAssertEqual(store.skill(named: "First")?.description, "Original")
    }
}
