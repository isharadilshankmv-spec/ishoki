import XCTest
@testable import Poki

@MainActor
final class FramePacingProbeRetentionTests: XCTestCase {
    func testProbeKeepsOnlyTheRecentLogWindow() {
        let probe = FramePacingProbe()
        probe.start(notificationCenter: NotificationCenter())
        defer { probe.stop() }

        for index in 0..<240 {
            probe.note("synthetic diagnostic \(index)")
        }

        XCTAssertEqual(probe.lines.count, 120)
        XCTAssertEqual(probe.lines.first, "synthetic diagnostic 120")
        XCTAssertEqual(probe.lines.last, "synthetic diagnostic 239")
    }
}
