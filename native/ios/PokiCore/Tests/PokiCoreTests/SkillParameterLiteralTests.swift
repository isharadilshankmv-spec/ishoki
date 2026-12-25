import XCTest
@testable import PokiCore

final class SkillParameterLiteralTests: XCTestCase {
    func testInsertedValuesAreNotExpandedAsOtherParameters() {
        // Both directions make this independent of Dictionary iteration order.
        XCTAssertEqual("{{a}} {{b}}".replacingParams(["a": "{{b}}", "b": "{{a}}"]), "{{b}} {{a}}")
        XCTAssertEqual("{{a}}/{{a}}/{{missing}}".replacingParams(["a": "quoted \"text\"\n" ]), "quoted \"text\"\n/quoted \"text\"\n/{{missing}}")
    }
}
