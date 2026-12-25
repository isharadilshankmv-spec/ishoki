import XCTest
@testable import Poki

@MainActor
final class SensesPromptSamplingTests: XCTestCase {
    func testSpreadSamplesIncludeTheLatestRead() {
        let entries = (0..<15).map { index in
            HistoryEntry(id: Int64(index), at: Date(timeIntervalSince1970: Double(index * 60)),
                         app: "com.example.fixture", title: "sample-\(index)-title", text: "text")
        }
        let prompt = SensesSuggestions.followUpPrompt(from: entries, using: .onDevice)
        XCTAssertTrue(prompt.contains("sample-0-title"))
        XCTAssertTrue(prompt.contains("sample-14-title"))
        XCTAssertEqual(prompt.components(separatedBy: "-title").count - 1, 14)
    }

    func testSingleReadRemainsAvailable() {
        let entry = HistoryEntry(id: 1, at: Date(), app: "com.example.fixture", title: "Only sample", text: "text")
        XCTAssertTrue(SensesSuggestions.followUpPrompt(from: [entry], using: .onDevice).contains("Only sample"))
        XCTAssertTrue(SensesSuggestions.followUpPrompt(from: [], using: .onDevice).isEmpty)
    }
}
