import XCTest
@testable import PokiCore

final class PromptStateLimitTests: XCTestCase {
    func testNegativeStateLimitBehavesLikeZero() {
        let decider = PromptDecider(name: "Fixture", maxState: -1) { _, _ in nil }
        XCTAssertEqual(decider.maxState, 0)
        XCTAssertEqual(PromptDecider.prompt(state: "private state", questions: [], maxState: decider.maxState), PromptDecider.prompt(state: "private state", questions: [], maxState: 0))
    }
}
