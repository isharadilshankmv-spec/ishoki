import XCTest
@testable import PokiCore

final class UnreadableMemoryArchiveTests: XCTestCase {
    func testDistinctUnreadableInputsAlwaysKeepRecoverableCopies() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("memory.json")
        var originals: [Data] = []
        for i in 0..<4 {
            let data = Data("unreadable original \(i)".utf8)
            originals.append(data)
            try data.write(to: url)
            _ = SkillStore(url: url)
        }
        let copies = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0 != url }
        let recovered = try copies.map { try Data(contentsOf: $0) }
        for original in originals { XCTAssertTrue(recovered.contains(original), "Each original remains recoverable") }
    }
}
