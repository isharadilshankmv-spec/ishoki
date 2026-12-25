import XCTest
@testable import PokiCore

final class StreamOffsetOverflowTests: XCTestCase {
    func testUnrepresentableChunkEndStopsTheStream() {
        var stream = StreamTextGuard()
        XCTAssertEqual(stream.feed(.init(text: "x", offset: Int.max)), "")
        XCTAssertNotNil(stream.diverged)
        XCTAssertEqual(stream.missingCount, 0)
        XCTAssertEqual(stream.feed("back\n"), "")
    }
}
