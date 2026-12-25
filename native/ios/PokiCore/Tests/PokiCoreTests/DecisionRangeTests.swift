import XCTest
@testable import PokiCore

final class DecisionRangeTests: XCTestCase {
    func testInvalidChoiceConfidenceIsNotPromotedToCertainty() throws {
        let question = DecisionQuestion(id: "move", instructions: "Pick", kind: .choice([("go", "Go"), ("stop", "Stop")]))
        for value in ["-0.1", "1.5", "\"inf\"", "\"nan\""] {
            let system = "{\"answers\":{\"move\":{\"choice\":\"go\",\"confidence\":\(value)}}}"
            let openai = "{\"answers\":[{\"name\":\"move\",\"choice\":\"go\",\"confidence\":\(value)}]}"
            XCTAssertThrowsError(try SystemOneDecider.answers(in: Data(system.utf8), to: [question]))
            XCTAssertThrowsError(try SystemOneDecider.openAIAnswers(in: Data(openai.utf8), to: [question]))
        }
    }
}
