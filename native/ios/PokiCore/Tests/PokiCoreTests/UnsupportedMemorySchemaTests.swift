import XCTest
@testable import PokiCore

final class UnsupportedMemorySchemaTests: XCTestCase {
    func testUnknownSchemaIsPreservedBeforeAnOlderStoreWrites() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("memory.json")
        let original = Data(#"{"schema":"poki.agent-backup/99","skills":[],"notes":[],"runs":[],"futureField":{"marker":"keep-original"}}"#.utf8)
        try original.write(to: url)
        let store = SkillStore(url: url)
        XCTAssertEqual(try Data(contentsOf: url), original, "Loading alone leaves the source unchanged")
        store.remember("A later owner note", by: SkillStore.owner)
        let siblings = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter { $0 != url }
        XCTAssertTrue(try siblings.contains { try Data(contentsOf: $0) == original }, "Preserve unknown fields before a supported-schema write")
        XCTAssertNotNil(SkillStore(url: url).note("A later owner note"))
    }

    func testFailedPreservationBlocksPrimaryOverwriteAndRetriesLater() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("memory.json")
        let original = Data(#"{"schema":"poki.agent-backup/99","skills":[],"notes":[],"runs":[],"futureField":"retain"}"#.utf8)
        try original.write(to: url)
        let aside = directory.appendingPathComponent("poki-memory.unsupported-\(SkillStore.hash(original)).json")
        try FileManager.default.createDirectory(at: aside, withIntermediateDirectories: false)
        let store = SkillStore(url: url)
        store.remember("Pending note", by: SkillStore.owner)
        XCTAssertEqual(try Data(contentsOf: url), original)
        try FileManager.default.removeItem(at: aside)
        store.remember("Later note", by: SkillStore.owner)
        XCTAssertEqual(try Data(contentsOf: aside), original)
        XCTAssertNotNil(SkillStore(url: url).note("Later note"))
    }

    func testSupportedFileDoesNotCreateAnUnnecessaryArchive() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("memory.json")
        SkillStore(url: url).remember("Supported note", by: SkillStore.owner)
        XCTAssertNotNil(SkillStore(url: url).note("Supported note"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["memory.json"])
    }
}
