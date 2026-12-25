import XCTest
@testable import PokiCore

final class MemoryBackupWriteTests: XCTestCase {
    func testFailedBackupWriteDoesNotAdvanceItsMarkerOrResurrectAnOldNote() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("memory.json")
        let backup = directory.appendingPathComponent("backup")
        let target = backup.appendingPathComponent(SkillStore.backupName)
        let marker = backup.appendingPathComponent(".last-written")
        let store = SkillStore(url: url, backupDirectory: backup)
        let note = try XCTUnwrap(store.remember("An old preference", by: "Poki"))
        let originalBackup = try Data(contentsOf: target)
        let originalMarker = try Data(contentsOf: marker)
        try FileManager.default.removeItem(at: target)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)

        XCTAssertTrue(store.forgetNote(note.id))
        XCTAssertTrue(SkillStore(url: url).notes.isEmpty, "The primary save still succeeds")
        XCTAssertEqual(try Data(contentsOf: marker), originalMarker)
        try FileManager.default.removeItem(at: target)
        try originalBackup.write(to: target)
        XCTAssertNil(store.importRestoredBackup(), "Our unchanged old backup is not an external restore")
        XCTAssertTrue(store.notes.isEmpty)
        XCTAssertNil(SkillStore(url: url, backupDirectory: backup).importRestoredBackup())

        store.remember("A new preference", by: "Poki")
        XCTAssertNotEqual(try Data(contentsOf: marker), originalMarker)
        XCTAssertNil(store.importRestoredBackup(), "A successful later write advances the marker")
    }
}
