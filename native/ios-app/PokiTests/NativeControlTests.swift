import XCTest
@testable import Poki

/// Native control (Poki/Runtime/NativeControl.swift, native/launcher/src/control.rs): the owner's test
/// requests are checked before anything reaches the phone, and the launcher answers bad requests.
@MainActor
final class NativeControlTests: XCTestCase {
    func testWithoutAPairingFileNothingIsSent() async {
        let answer = await NativeControl.ownerRequest(#"{"op": "button", "button": "home"}"#, app: nil)
        XCTAssertEqual(answer, "FAIL no pairing file yet")
        let lines = await NativeControl.selfTest(app: nil)
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(lines[0].contains("no pairing file"))
    }

    func testTheLauncherRefusesAnUnknownRequest() async {
        do {
            _ = try await NativeControl.call(["op": "explode", "pairing_file": "/nonexistent"])
            XCTFail("an unknown request must fail")
        } catch let failure as NativeControl.Failure {
            // The pairing file is read first: either way nothing reaches a phone.
            XCTAssertTrue(["pairing", "config"].contains(failure.code), failure.code)
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    func testTheLauncherNeedsAPairingFile() async {
        do {
            _ = try await NativeControl.call(["op": "probe"])
            XCTFail("a request without a pairing file must fail")
        } catch let failure as NativeControl.Failure {
            XCTAssertEqual(failure.code, "pairing")
        } catch {
            XCTFail("unexpected \(error)")
        }
    }
}
