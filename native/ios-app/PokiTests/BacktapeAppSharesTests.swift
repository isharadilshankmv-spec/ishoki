import XCTest
@testable import Poki

@MainActor
final class BacktapeAppSharesTests: XCTestCase {
    func testSafariDisplayNameAndBundleIDShareOneIdentity() {
        let start = Date()
        let entries = ["Safari", "com.apple.mobilesafari"].enumerated().map {
            HistoryEntry(id: Int64($0.offset), at: start, app: $0.element, title: "", text: "")
        }
        let shares = BacktapeApps.shares(HistorySpan(start: start, end: start.addingTimeInterval(600), entries: entries))
        XCTAssertEqual(shares.count, 1)
        XCTAssertEqual(shares.first?.app.lowercased(), "com.apple.mobilesafari")
        XCTAssertEqual(shares.first?.share, 1)
    }

    func testUnrelatedAppsWithSameDisplayNameStaySeparate() {
        let ids = ["com.auditfirst.twin", "org.auditsecond.twin", "COM.AUDITFIRST.TWIN"]
        XCTAssertEqual(BacktapeApps.name(ids[0]), BacktapeApps.name(ids[1]))
        let start = Date()
        let entries = ids.enumerated().map { HistoryEntry(id: Int64($0.offset), at: start, app: $0.element, title: "", text: "") }
        let shares = BacktapeApps.shares(HistorySpan(start: start, end: start.addingTimeInterval(600), entries: entries))
        XCTAssertEqual(shares.count, 2)
        let byID = Dictionary(uniqueKeysWithValues: shares.map { ($0.app.lowercased(), $0.share) })
        XCTAssertEqual(byID[ids[0]] ?? 0, 2.0 / 3, accuracy: 0.001)
        XCTAssertEqual(byID[ids[1]] ?? 0, 1.0 / 3, accuracy: 0.001)
    }
}
