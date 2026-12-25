import XCTest
@testable import PokiCore

final class SkillImportCapTests: XCTestCase {
    private func skill(_ name: String, locked: Bool = false) -> Skill {
        Skill(name: name, description: name, app: nil, steps: [], params: [:], expect: [], read: [],
              runs: 0, ok: 0, failuresInARow: 0, lastStop: nil, lastMs: nil,
              savedBy: SkillStore.owner, created: Date(), updated: Date(), locked: locked ? true : nil)
    }

    func testImportAppliesTheSkillCapAndPreservesLockedSkillsOnDisk() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("memory.json")
        let store = SkillStore(url: url)
        XCTAssertTrue(store.save(skill("locked-a", locked: true)))
        XCTAssertTrue(store.save(skill("locked-b", locked: true)))
        let incoming = (0...SkillStore.maxSkills).map { skill("import-\($0)") }
        _ = try store.importData(SkillStore.encoder.encode(MemoryFile(skills: incoming)), by: "import")
        XCTAssertEqual(store.skills.count, SkillStore.maxSkills)
        XCTAssertTrue(store.skill(named: "locked-a")?.isLocked == true)
        XCTAssertTrue(store.skill(named: "locked-b")?.isLocked == true)
        XCTAssertNil(store.skill(named: "import-0"), "Trim oldest unlocked skills, as save does")
        XCTAssertNotNil(store.skill(named: "import-\(SkillStore.maxSkills)"))
        let reopened = SkillStore(url: url)
        XCTAssertEqual(reopened.skills.count, SkillStore.maxSkills)
        XCTAssertEqual(reopened.skills.map(\.name), store.skills.map(\.name))
    }

    func testImportNeverEvictsLockedSkillsEvenWhenTheyExceedTheCap() throws {
        let store = SkillStore(url: nil)
        let incoming = (0...SkillStore.maxSkills).map { skill("locked-\($0)", locked: true) }
        _ = try store.importData(SkillStore.encoder.encode(MemoryFile(skills: incoming)), by: "import")
        XCTAssertEqual(store.skills.count, SkillStore.maxSkills + 1)
        XCTAssertTrue(store.skills.allSatisfy(\.isLocked))
    }
}
