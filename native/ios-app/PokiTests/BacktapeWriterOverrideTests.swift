import Foundation
import XCTest
@testable import Poki

@MainActor
final class BacktapeWriterOverrideTests: XCTestCase {
    func testSummaryUsesTheInstalledSyntheticModelWithoutLoadingALocalModel() async throws {
        let saved = DefaultsSnapshot(keys: ["senses.model"])
        let previous = BacktapeWriter.testModel
        UserDefaults.standard.set("off", forKey: "senses.model")
        defer { BacktapeWriter.testModel = previous; saved.restore() }
        var asked: [String] = []
        BacktapeWriter.testModel = { text, instructions in
            asked.append(text + instructions)
            return "Synthetic title\nSynthetic summary body."
        }
        let entry = HistoryEntry(id: 1, at: Date(), app: "com.example.fixture", title: "Fixture", text: "Unique source text")
        let result = await BacktapeWriter.write([entry], period: "fixture period")
        XCTAssertEqual(result?.title, "Synthetic title")
        XCTAssertEqual(result?.body, "Synthetic summary body.")
        XCTAssertEqual(asked.count, 1)
        XCTAssertTrue(asked.first?.contains("Unique source text") ?? false)
        XCTAssertTrue(asked.first?.contains("fixture period") ?? false)
    }

    func testEmptyHistoryDoesNotInvokeTheSyntheticModel() async {
        let previous = BacktapeWriter.testModel
        defer { BacktapeWriter.testModel = previous }
        var calls = 0
        BacktapeWriter.testModel = { _, _ in calls += 1; return "Unexpected" }
        let result = await BacktapeWriter.write([])
        XCTAssertNil(result)
        XCTAssertEqual(calls, 0)
    }
}
