import XCTest
@testable import PokiCore

final class ScreenGeometryParsingTests: XCTestCase {
    func testMalformedGeometryDoesNotShiftCoordinates() {
        for geometry in ["[1,bad,2,3,4]", "[1,,2,3,4]", "[nan,2,3,4]", "[1,2,-3,4]", "(1,bad,2)", "(inf,2)"] {
            let row = FastVoiceSafetyGuard.parseScreenTextRows(in: #"1 Button "Continue" "# + geometry).first
            XCTAssertNotNil(row)
            XCTAssertNil(row?.frame, geometry)
            XCTAssertNil(row?.center, geometry)
        }
    }
    func testValidGeometryStillSuppliesTouchCoordinates() {
        let rows = FastVoiceSafetyGuard.parseScreenTextRows(in: #"1 Button "Continue" [1,2,30,40]"# + "\n" + #"2 Button "Next" (20,30)"#)
        XCTAssertEqual(rows[0].center?.x, 16)
        XCTAssertEqual(rows[0].center?.y, 22)
        XCTAssertEqual(rows[1].center?.x, 20)
    }
}
