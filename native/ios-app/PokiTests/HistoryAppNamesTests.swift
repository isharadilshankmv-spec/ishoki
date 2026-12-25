import XCTest
@testable import Poki

final class HistoryAppNamesTests: XCTestCase {
    func testDecodesJSONEscapesInStoreName() async throws {
        let id = "com.audit.fixture." + UUID().uuidString.lowercased()
        defer {
            var names = UserDefaults.standard.dictionary(forKey: "history.appNames") ?? [:]
            names.removeValue(forKey: id)
            UserDefaults.standard.set(names, forKey: "history.appNames")
        }
        let payload = #"{"resultCount":1,"results":[{"trackName":"Caf\u00e9 \ud83d\udc3b: Notes","description":"raw"}]}"#
        let loaded = await HistoryAppNames.load(id) { url in
            (Data(payload.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        XCTAssertTrue(loaded)
        XCTAssertEqual(HistoryAppNames.name(id), "Café 🐻")
    }
}
