import XCTest
@testable import Poki

/// What Fast Voice says when a request ends (FastVoiceSpokenResult): what it really did on the phone,
/// or why not, instead of a bare "Done." (the owner, Dec 25 2026: "instead of done, say what happened").
@MainActor
final class FastVoiceSpokenResultTests: XCTestCase {
    private var savedPreference: String = AppLocalization.system

    override func setUp() async throws {
        savedPreference = AppLocalization.shared.preference
        AppLocalization.shared.preference = "en"
    }

    override func tearDown() async throws {
        AppLocalization.shared.preference = savedPreference
    }

    private func report(_ steps: [FastVoiceStep], summary: String? = nil, sensitive: Bool = false) -> FastVoiceRunReport {
        var report = FastVoiceRunReport()
        for step in steps { report.add(step) }
        report.summary = summary
        report.sensitive = sensitive
        return report
    }

    func testItSaysWhatItDidInsteadOfDone() {
        let did = report([
            FastVoiceStep(.launch, name: "YouTube"),
            FastVoiceStep(.tap, name: "Search"),
        ])
        let said = FastVoiceSpokenResult.sentence(for: .completed, report: did)
        XCTAssertEqual(said, "Opened YouTube and tapped “Search”.")
        XCTAssertNotEqual(said, "Done.")
    }

    func testTheStepsItReallyTookWinOverThePlannersOwnSummary() {
        let did = report([FastVoiceStep(.launch, name: "Notes"), FastVoiceStep(.type)], summary: "I wrote it down.")
        XCTAssertEqual(FastVoiceSpokenResult.sentence(for: .completed, report: did), "Opened Notes and typed the text.")
    }

    func testWithNoStepRecordedItUsesTheSummaryOrSaysNothingChanged() {
        XCTAssertEqual(
            FastVoiceSpokenResult.sentence(for: .completed, report: report([], summary: "  **Turned the volume up** ")),
            "Turned the volume up."
        )
        XCTAssertEqual(
            FastVoiceSpokenResult.sentence(for: .completed, report: report([])),
            "I didn't need to change anything."
        )
        // A summary that is not a sentence is not said.
        XCTAssertEqual(
            FastVoiceSpokenResult.sentence(for: .completed, report: report([], summary: "Ok")),
            "I didn't need to change anything."
        )
    }

    func testItsOwnSummaryIsNotSaidWhenTheRequestWasPrivate() {
        let did = report([
            FastVoiceStep(.launch, name: "Notes"),
            FastVoiceStep(.tap, name: "Send"),
            FastVoiceStep(.type),
            FastVoiceStep(.key),
        ], summary: "Sent the payment to Sam.", sensitive: true)
        let said = FastVoiceSpokenResult.sentence(for: .completed, report: did) ?? ""
        XCTAssertTrue(said.hasPrefix("Opened Notes"), said)
        XCTAssertTrue(said.contains("typed the text"), said)
        XCTAssertTrue(said.hasSuffix("pressed a key."), said)
        XCTAssertFalse(said.contains("Send"), said)
        XCTAssertFalse(said.contains("payment"), said)
    }

    func testADispatchedTurnSaysItCouldNotCheckTheResult() {
        let did = report([FastVoiceStep(.launch, name: "YouTube")])
        XCTAssertEqual(
            FastVoiceSpokenResult.sentence(for: .dispatched, report: did),
            "Opened YouTube, but I couldn't check that it worked."
        )
        XCTAssertEqual(
            FastVoiceSpokenResult.sentence(for: .dispatched, report: report([])),
            "I sent it, but couldn't check that it worked."
        )
    }

    func testAFailureAddsTheShortReasonToWhatItDid() {
        let did = report([FastVoiceStep(.launch, name: "Notes")])
        XCTAssertEqual(
            FastVoiceSpokenResult.sentence(for: .failed("The **Send** button wasn't on screen. I looked twice."), report: did),
            "Opened Notes. The Send button wasn't on screen."
        )
        XCTAssertEqual(
            FastVoiceSpokenResult.sentence(for: .failed("I couldn't find the app."), report: report([])),
            "I couldn't find the app."
        )
    }

    func testNothingIsSaidWhenTheOwnerDecidesOrStops() {
        let did = report([FastVoiceStep(.launch, name: "Notes")])
        for outcome: FastVoiceRunOutcome in [
            .needsOwnerApproval("Approve in the app."), .declined("No."), .cancelled,
        ] {
            XCTAssertNil(FastVoiceSpokenResult.sentence(for: outcome, report: did))
        }
    }

    func testRepeatedStepsAreGroupedAndLongRunsShortened() {
        XCTAssertEqual(
            FastVoiceSpokenResult.didPhrase([
                FastVoiceStep(.tap), FastVoiceStep(.tap), FastVoiceStep(.tap),
            ]),
            "tapped 3 buttons"
        )
        XCTAssertEqual(
            FastVoiceSpokenResult.didPhrase([FastVoiceStep(.scroll), FastVoiceStep(.scroll)]),
            "scrolled"
        )
        // At most three parts: the first and the last two, with a wait left out.
        let long = FastVoiceSpokenResult.didPhrase([
            FastVoiceStep(.launch, name: "Notes"),
            FastVoiceStep(.tap, name: "New"),
            FastVoiceStep(.type),
            FastVoiceStep(.wait),
            FastVoiceStep(.back),
            FastVoiceStep(.scroll),
        ]) ?? ""
        XCTAssertTrue(long.hasPrefix("opened Notes"), long)
        XCTAssertTrue(long.contains("went back"), long)
        XCTAssertTrue(long.hasSuffix("scrolled"), long)
        XCTAssertFalse(long.contains("New"), long)
        XCTAssertFalse(long.contains("typed"), long)
        XCTAssertNil(FastVoiceSpokenResult.didPhrase([FastVoiceStep(.wait), FastVoiceStep(.other)]))
    }

    func testATappedButtonsLabelIsSaidOnlyWhenItIsASafeWord() {
        XCTAssertEqual(FastVoiceSpokenResult.tappedLabel(#"tap 12 ("Send")"#), "Send")
        XCTAssertEqual(FastVoiceSpokenResult.tappedLabel(#"tap 12 ("Open YouTube")"#), "Open YouTube")
        XCTAssertNil(FastVoiceSpokenResult.tappedLabel(#"tap 12 ("2038")"#), "keypad digits are never said")
        XCTAssertNil(FastVoiceSpokenResult.tappedLabel(#"tap 12 ("•••")"#))
        XCTAssertNil(FastVoiceSpokenResult.tappedLabel("tap 12"))
        XCTAssertNil(FastVoiceSpokenResult.tappedLabel(#"tap 12 ("\#(String(repeating: "a", count: 37))")"#))
    }

    func testSummaryIsFlattenedAndKeptShort() {
        XCTAssertEqual(FastVoiceSpokenResult.cleanSummary("**Opened** `Notes`.\nAll done"), "Opened Notes. All done.")
        XCTAssertNil(FastVoiceSpokenResult.cleanSummary(String(repeating: "word ", count: 40)))
        XCTAssertNil(FastVoiceSpokenResult.cleanSummary("   "))
    }

    func testInChineseTheSentenceEndsWithAFullStop() {
        AppLocalization.shared.preference = "zh-Hans"
        XCTAssertEqual(
            FastVoiceSpokenResult.sentence(for: .completed, report: report([FastVoiceStep(.launch, name: "YouTube")])),
            "打开了YouTube。"
        )
        AppLocalization.shared.preference = "zh-Hant"
        XCTAssertEqual(
            FastVoiceSpokenResult.sentence(for: .completed, report: report([FastVoiceStep(.scroll)])),
            "捲動了頁面。"
        )
    }
}
