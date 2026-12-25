import XCTest
@testable import PokiCore

final class ActionLineQuoteTests: XCTestCase {
    func testQuotedArgumentsRejectAdditionalTokens() {
        for line in [#"done "ok" "extra""#, #"launch "Notes" "Mail""#, #"scroll_to "Top" "Bottom""#, #"tap "Save" "Delete""#, #"launch "Notes"#, #"launch """#] {
            var parser = SingleLineActionParser()
            let result = parser.feed(line + "\n")
            XCTAssertEqual(result.count, 1)
            if case .rejected = result.first {} else { XCTFail("Accepted extra tokens: \(line)") }
            XCTAssertFalse(parser.doneSeen)
        }
    }
    func testQuotedEscapesHaveTheSameMeaningForTypeAndOtherVerbs() {
        var parser = SingleLineActionParser()
        let result = parser.feed(#"type "line\nnext\tvalue""# + "\n" + #"done "line\nnext\tvalue""# + "\n")
        guard result.count == 2 else { return XCTFail("Missing lines") }
        if case .action(_, let action, _) = result[0] { XCTAssertEqual(action["type"]?.string, "line\nnext\tvalue") }
        if case .done(_, let summary) = result[1] { XCTAssertEqual(summary, "line\nnext\tvalue") }
    }
}
