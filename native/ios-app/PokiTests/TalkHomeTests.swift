import SwiftUI
import XCTest
@testable import Poki

/// Ishoki's home page is one big Talk button (the owner, Dec 26 2026: "Minimal, one big Talk button"):
/// what it says while no talk is on, and what it shows of a talk.
@MainActor
final class TalkHomeTests: XCTestCase {
    func testTheHomePageIsTheTalkButton() {
        XCTAssertTrue(TalkHome.on)
    }

    func testWithNoTalkOnTheButtonSaysWhatATapDoesAndWhatToSay() {
        XCTAssertEqual(TalkHomeButton.word(nil), "Tap to talk")
        XCTAssertEqual(TalkHomeButton.line(nil, caption: nil), "Say what you want done on this iPhone")
        // What an earlier talk heard is not said once it is over.
        XCTAssertEqual(TalkHomeButton.line(nil, caption: "text Mom"), "Say what you want done on this iPhone")
    }

    func testATalkShowsItsOwnWordAndWhatItHeardOrHowToEndIt() {
        let previous = AppLocalization.shared.preference
        AppLocalization.shared.preference = "en"
        defer { AppLocalization.shared.preference = previous }
        for state in [TalkState.connecting, .listening, .hearing, .thinking, .acting, .speaking, .interrupted] {
            XCTAssertEqual(TalkHomeButton.word(state), state.word, "\(state)")
            XCTAssertFalse(TalkHomeButton.word(state).isEmpty, "\(state)")
            XCTAssertEqual(TalkHomeButton.line(state, caption: nil), "Tap to end", "\(state)")
            XCTAssertEqual(TalkHomeButton.line(state, caption: "  \n"), "Tap to end", "\(state)")
            XCTAssertEqual(TalkHomeButton.line(state, caption: "  text Mom I’m on my way \n"), "text Mom I’m on my way", "\(state)")
        }
    }

    /// The bars in the button are the talk's own mark's (`TalkOrb`): the same mode for the same state.
    func testTheButtonsBarsFollowTheTalk() {
        XCTAssertEqual(TalkHomeButton.bars(.connecting), .initializing)
        XCTAssertEqual(TalkHomeButton.bars(.listening), .listening)
        XCTAssertEqual(TalkHomeButton.bars(.hearing), .speaking)
        XCTAssertEqual(TalkHomeButton.bars(.thinking), .thinking)
        XCTAssertEqual(TalkHomeButton.bars(.acting), .thinking)
        XCTAssertEqual(TalkHomeButton.bars(.speaking), .speaking)
        XCTAssertEqual(TalkHomeButton.bars(.interrupted), .quiet)
        XCTAssertEqual(TalkHomeButton.bars(.failed("x")), .quiet)
    }
}
