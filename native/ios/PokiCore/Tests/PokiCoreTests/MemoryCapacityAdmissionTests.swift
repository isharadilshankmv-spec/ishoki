import XCTest
@testable import PokiCore

final class MemoryCapacityAdmissionTests: XCTestCase {
    private func skill(_ name: String, locked: Bool = false) -> Skill {
        Skill(name: name, description: name, app: nil, steps: [], params: [:], expect: [], read: [],
              runs: 0, ok: 0, failuresInARow: 0, lastStop: nil, lastMs: nil,
              savedBy: SkillStore.owner, created: Date(), updated: Date(), locked: locked ? true : nil)
    }

    func testToolsExplainLockedCapacityForValidSkillAndNoteRequests() async throws {
        let store = SkillStore(url: nil)
        for i in 0..<SkillStore.maxSkills { store.save(skill("Locked \(i)", locked: true)) }
        for i in 0..<SkillStore.maxNotes { store.remember("Locked note \(i)", by: "Poki", locked: true) }
        let helper = RoutineTests()
        let (core, _, _) = helper.core(store)
        let save = await helper.recordAbout(core)
        XCTAssertTrue(save.isError)
        XCTAssertTrue(save.text.contains("capacity is occupied by locked entries"), save.text)
        XCTAssertFalse(save.text.contains("another name"), save.text)
        let remember = await core.call("routines", ["action": "remember", "text": "Valid new fact"])
        XCTAssertTrue(remember.isError)
        XCTAssertTrue(remember.text.contains("capacity is occupied by locked entries"), remember.text)
        XCTAssertFalse(remember.text.contains("give the text"), remember.text)
    }

    func testToolStillExplainsEmptyTextAndLockedExistingSkill() async throws {
        let store = SkillStore(url: nil)
        store.save(skill("iOS version", locked: true))
        let helper = RoutineTests()
        let (core, _, _) = helper.core(store)
        let empty = await core.call("routines", ["action": "remember", "text": "   "])
        XCTAssertTrue(empty.text.contains("give the text"), empty.text)
        let save = await helper.recordAbout(core)
        XCTAssertTrue(save.text.contains("another name"), save.text)
        XCTAssertFalse(save.text.contains("capacity"), save.text)
    }

    func testSaveReportsRejectionWhenLockedSkillsLeaveNoRoom() throws {
        let store = SkillStore(url: nil)
        for i in 0..<SkillStore.maxSkills { XCTAssertTrue(store.save(skill("Locked \(i)", locked: true))) }
        let history = store.changes
        XCTAssertFalse(store.save(skill("Rejected")))
        XCTAssertNil(store.skill(named: "Rejected"))
        XCTAssertEqual(store.changes, history)
        XCTAssertTrue(store.save(skill("Owner locked addition", locked: true)))
        XCTAssertNotNil(store.skill(named: "Owner locked addition"))
    }

    func testRememberReportsRejectionWithoutRecordingAnUnsavedNote() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("memory.json")
        let store = SkillStore(url: url)
        for i in 0..<SkillStore.maxNotes { store.remember("Locked \(i)", by: "Poki", locked: true) }
        let before = try Data(contentsOf: url)
        XCTAssertNil(store.remember("Rejected", by: "Poki"))
        XCTAssertNil(store.note("Rejected"))
        XCTAssertEqual(try Data(contentsOf: url), before)
        XCTAssertNotNil(store.remember("Owner locked addition", by: SkillStore.owner, locked: true))
        XCTAssertNotNil(SkillStore(url: url).note("Owner locked addition"))
    }
}
