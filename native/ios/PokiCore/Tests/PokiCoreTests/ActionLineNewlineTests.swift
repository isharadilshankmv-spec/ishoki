import XCTest
@testable import PokiCore

final class ActionLineNewlineTests: XCTestCase {
    func testCRLFAndSplitCRLFProduceSeparateActions() {
        for chunks in [["tap 1\r\nback\r\ndone \"ok\"\r\ntap 2\r\n"], ["tap 1\r", "\nback\r", "\ndone \"ok\"\r", "\ntap 2\r\n"]] {
            var parser = SingleLineActionParser()
            let lines = chunks.flatMap { parser.feed($0) } + parser.flush()
            XCTAssertEqual(lines.count, 3)
            XCTAssertTrue(parser.doneSeen)
            guard lines.count == 3 else { continue }
            if case .action(_, let action, _) = lines[0] { XCTAssertEqual(action["tap"]?.int, 1) } else { XCTFail("tap lost") }
            if case .action(_, let action, _) = lines[1] { XCTAssertEqual(action["back"]?.bool, true) } else { XCTFail("back lost") }
        }
    }
}
