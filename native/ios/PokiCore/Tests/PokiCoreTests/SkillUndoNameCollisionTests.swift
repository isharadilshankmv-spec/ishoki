import XCTest
@testable import PokiCore

final class SkillUndoNameCollisionTests: XCTestCase {
    func testUndoRenameRefusesANameReusedByAnotherSkillAndCanRetry() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        for occupiedName in ["Original", "original"] {
            let url = dir.appendingPathComponent(UUID().uuidString + ".json")
            let store = SkillStore(url: url)
            func skill(_ name: String, description: String) -> Skill {
                Skill(name: name, description: description, app: nil, steps: [], params: [:], expect: [], read: [],
                      runs: 0, ok: 0, failuresInARow: 0, lastStop: nil, lastMs: nil,
                      savedBy: SkillStore.owner, created: Date(), updated: Date())
            }
            XCTAssertTrue(store.save(skill("Original", description: "first skill")))
            XCTAssertTrue(store.rename("Original", to: "Renamed"))
            let rename = try XCTUnwrap(store.changes.first)
            XCTAssertTrue(store.save(skill(occupiedName, description: "replacement skill")))

            let undone = store.undo(rename.id)
            XCTAssertFalse(undone, "Undo must not create two skills with the same case-insensitive name")
            guard !undone else { continue }
            XCTAssertEqual(store.skill(named: "Renamed")?.description, "first skill")
            XCTAssertEqual(store.skill(named: occupiedName)?.description, "replacement skill")
            XCTAssertNotEqual(store.changes.first { $0.id == rename.id }?.undone, true)
            let reopened = SkillStore(url: url)
            XCTAssertEqual(try SkillStore.encoder.encode(reopened.skills), try SkillStore.encoder.encode(store.skills))

            XCTAssertTrue(store.forget(occupiedName))
            XCTAssertTrue(store.undo(rename.id), "The rejected undo must remain retryable once the name is free")
            XCTAssertNil(store.skill(named: "Renamed"))
            XCTAssertEqual(store.skill(named: "Original")?.description, "first skill")
            XCTAssertEqual(store.skills.count, 1)
        }
    }
}
