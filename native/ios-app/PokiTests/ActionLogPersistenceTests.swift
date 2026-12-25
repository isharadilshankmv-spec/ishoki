import XCTest
@testable import Poki

@MainActor
final class ActionLogPersistenceTests: XCTestCase {
    func testAppendSeparatesUnterminatedTail() async throws {
        for broken in [false, true] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let file = folder.appendingPathComponent("actions.jsonl")
            let old = ActionLog.Entry(at: Date(), text: "Earlier", app: nil, ok: true, session: nil)
            let initial = broken ? Data(#"{"incomplete":"#.utf8) : try JSONEncoder().encode(old)
            try initial.write(to: file)
            let log = ActionLog(file: file)
            log.add("Newest", app: nil, ok: true, session: nil)
            log.flush()
            let data = try Data(contentsOf: file)
            let decoded = data.split(separator: 0x0A).compactMap { try? JSONDecoder().decode(ActionLog.Entry.self, from: Data($0)) }
            XCTAssertEqual(decoded.map(\.text), broken ? ["Newest"] : ["Earlier", "Newest"])
        }
    }
}
