import XCTest
@testable import PokiCore

final class StreamAttemptTests: XCTestCase {
    func testOffsetlessRetryReplaysPrefixWithoutRepeatingActions() {
        var stream = StreamTextGuard()
        XCTAssertEqual(stream.feed(.init(text: "back\n", attempt: 0)), "back\n")
        XCTAssertEqual(stream.feed(.init(text: "ba", attempt: 1)), "")
        XCTAssertEqual(stream.feed(.init(text: "ck\ntap 1\n", attempt: 1)), "tap 1\n")
        XCTAssertEqual(stream.attempt, 1)
        XCTAssertEqual(stream.restarts, 1)
        XCTAssertEqual(stream.feed(.init(text: "tap 99\n", attempt: 0)), "")
        XCTAssertEqual(stream.emittedText, "back\ntap 1\n")
    }
    func testOffsetlessDivergentRetryStopsBeforeEmittingNewText() {
        var stream = StreamTextGuard()
        _ = stream.feed(.init(text: "tap 1\n", attempt: 0))
        XCTAssertEqual(stream.feed(.init(text: "tap 2\n", attempt: 1)), "")
        XCTAssertNotNil(stream.diverged)
    }
}
