import UIKit
import XCTest
@testable import Poki

@MainActor
final class MarqueeReattachmentTests: XCTestCase {
    func testReattachingDuringDragRestResumesTheClock() async throws {
        let clock = MarqueeDisplayClock()
        defer { clock.invalidate() }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let row = MarqueeScrollView(frame: CGRect(x: 0, y: 0, width: 390, height: 48), clock: clock)
        window.addSubview(row)
        row.speed = 18
        XCTAssertTrue(clock.isRunning)

        row.scrollViewWillBeginDragging(row)
        row.scrollViewDidEndDragging(row, willDecelerate: false)
        row.removeFromSuperview()
        window.addSubview(row)
        XCTAssertFalse(clock.isRunning, "The remaining drag rest must still apply")

        let deadline = ContinuousClock.now + .seconds(4)
        while !clock.isRunning && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(clock.isRunning, "The shared display clock must resume after the original rest window")
    }
}
