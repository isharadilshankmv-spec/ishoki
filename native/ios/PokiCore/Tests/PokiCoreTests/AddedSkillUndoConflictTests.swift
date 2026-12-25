import XCTest
@testable import PokiCore

final class AddedSkillUndoConflictTests: XCTestCase {
    private func skill(_ description: String) -> Skill {
        Skill(name: "Saved skill", description: description, app: nil, steps: [], params: [:], expect: [], read: [],
              runs: 0, ok: 0, failuresInARow: 0, lastStop: nil, lastMs: nil,
              savedBy: SkillStore.owner, created: Date(), updated: Date())
    }

    func testReplayBookkeepingDoesNotPreventUndoOfAnUneditedAddition() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("memory.json")
        let store = SkillStore(url: url)
        XCTAssertTrue(store.save(skill("Original")))
        let added = try XCTUnwrap(store.changes.first)
        XCTAssertTrue(store.update("Saved skill") {
            $0.runs = 1; $0.ok = 1; $0.lastMs = 123
            $0.failuresInARow = 0; $0.lastStop = nil; $0.fixes = 0
        })
        let reopened = SkillStore(url: url)
        XCTAssertTrue(reopened.undo(added.id))
        XCTAssertNil(reopened.skill(named: "Saved skill"))
    }

    func testReplayRepairStillPreventsUndo() throws {
        let store = SkillStore(url: nil)
        XCTAssertTrue(store.save(skill("Original")))
        let added = try XCTUnwrap(store.changes.first)
        store.update("Saved skill") {
            $0.runs = 1; $0.ok = 1
            $0.steps = [SkillStep(action: ["tap": "Repaired target"])]
        }
        XCTAssertFalse(store.undo(added.id))
        XCTAssertNotNil(store.skill(named: "Saved skill"))
    }

    func testOldAdditionCannotDeleteAReplacementWithTheSameName() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("memory.json")
        let store = SkillStore(url: url)
        XCTAssertTrue(store.save(skill("Original")))
        let added = try XCTUnwrap(store.changes.first)
        XCTAssertTrue(store.forget("Saved skill"))
        XCTAssertTrue(store.save(skill("Replacement")))
        let reopened = SkillStore(url: url)
        XCTAssertFalse(reopened.undo(added.id))
        XCTAssertEqual(reopened.skill(named: "Saved skill")?.description, "Replacement")
        XCTAssertNotEqual(reopened.changes.first { $0.id == added.id }?.undone, true)
    }

    func testOldAdditionCannotDeleteAnEditedSkillButUnchangedAdditionIsUndoable() throws {
        let store = SkillStore(url: nil)
        XCTAssertTrue(store.save(skill("Original")))
        let added = try XCTUnwrap(store.changes.first)
        XCTAssertTrue(store.update("Saved skill", by: SkillStore.owner) { $0.description = "Owner edit" })
        let edited = try XCTUnwrap(store.changes.first)
        XCTAssertFalse(store.undo(added.id))
        XCTAssertEqual(store.skill(named: "Saved skill")?.description, "Owner edit")
        XCTAssertTrue(store.undo(edited.id))
        XCTAssertTrue(store.undo(added.id))
        XCTAssertNil(store.skill(named: "Saved skill"))
    }
}
