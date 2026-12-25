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

    func testNativeInputIsOffUntilTheOwnerTurnsItOn() {
        let saved = UserDefaults.standard.object(forKey: NativeInput.key)
        defer { if let saved { UserDefaults.standard.set(saved, forKey: NativeInput.key) } else { UserDefaults.standard.removeObject(forKey: NativeInput.key) } }
        UserDefaults.standard.removeObject(forKey: NativeInput.key)
        XCTAssertFalse(NativeInput.on)
        guard case .fallBack("off") = NativeInput.perform(["op": "button", "button": "home"]) else {
            return XCTFail("with the switch off, every action goes through XCTest")
        }
    }

    func testPointsBecomeTheLaunchersScale() {
        let screen = CGSize(width: 402, height: 874)
        let middle = NativeInput.fixed(CGPoint(x: 201, y: 437), in: screen)
        XCTAssertEqual(middle.x, 32767.5, accuracy: 0.5)
        XCTAssertEqual(middle.y, 32767.5, accuracy: 0.5)
        let outside = NativeInput.fixed(CGPoint(x: -10, y: 2000), in: screen)
        XCTAssertEqual(outside.x, 0)
        XCTAssertEqual(outside.y, 65535)
        let tap = NativeInput.path([[(CGPoint(x: 0, y: 0), 0), (CGPoint(x: 0, y: 0), 0.05)]], screen: screen)
        XCTAssertEqual(tap?.count, 2)
        XCTAssertEqual(tap?.last?["t_ms"] as? Double ?? 0, 50, accuracy: 0.001)
        XCTAssertNil(NativeInput.path([[(CGPoint.zero, 0), (CGPoint.zero, 0.1)], [(CGPoint.zero, 0), (CGPoint.zero, 0.1)]], screen: screen),
                     "two fingers go through XCTest")
    }

    func testOnlyUnsentFailuresFallBack() {
        for code in ["no_hid", "no_display_service", "config", "ddi_missing", "pairing", "stream_refused", "not_typeable"] {
            XCTAssertTrue(NativeInput.notSent(code), code)
        }
        XCTAssertFalse(NativeInput.notSent("failed"), "a touch that failed on the way is not sent twice")
        XCTAssertFalse(NativeInput.notSent("launch_failed"))
    }
}
