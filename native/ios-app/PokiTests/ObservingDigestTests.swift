import XCTest
@testable import Poki

final class ObservingDigestTests: XCTestCase {
    func testInterleavedAppsCoalesceIndependently() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let records = [
            HistoryRecord(id: 1, at: start, kind: "leftOut", detail: "com.example.a"),
            HistoryRecord(id: 2, at: start.addingTimeInterval(60), kind: "leftOut", detail: "com.example.b"),
            HistoryRecord(id: 3, at: start.addingTimeInterval(120), kind: "leftOut", detail: "com.example.a"),
        ]
        let entries = ObservingDigest.entries(records)
        XCTAssertEqual(entries.count, 2)
        let a = entries.filter { $0.app == "com.example.a" }
        XCTAssertEqual(a.count, 1)
        XCTAssertEqual(a.first?.at, records[2].at)
        XCTAssertNotNil(a.first?.detail)
    }

    func testOutsideWindowRemainsSeparate() {
        let start = Date()
        let records = [
            HistoryRecord(id: 1, at: start, kind: "leftOut", detail: "com.example.a"),
            HistoryRecord(id: 2, at: start.addingTimeInterval(1800), kind: "leftOut", detail: "com.example.a"),
        ]
        XCTAssertEqual(ObservingDigest.entries(records).count, 2)
    }
}
