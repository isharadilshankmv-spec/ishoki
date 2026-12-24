import XCTest
@testable import Poki

/// Act, don't announce (ActNow): an answer that only promises is sent back to the model; a real answer,
/// a question, an offer or a plain "can't" is not.
final class ActNowTests: XCTestCase {
    func testAPromiseWithNothingDoneIsCaught() {
        for said in ["I'll check that now.", "Let me look into it.", "On it.", "One moment, checking your calendar.",
                     "I'm checking this right now.", "Sure, I'll send it to Sam right away.", "Okay, let me find that for you.",
                     "I'm going to open Maps and look it up.", "Checking now.", "I’ll ask the Finance bot."] {
            XCTAssertTrue(ActNow.onlyPromises(said), said)
        }
    }

    func testARealAnswerEnds() {
        for said in ["You have three meetings today: 9:00 standup, 12:00 lunch with Sam, 15:00 review.", "Done.",
                     "I've sent it.", "I can't do that without the screen.", "Do you want me to send it?",
                     "Should I send it now?", "Let me know if you need anything else.", "If you'd like, I'll set a reminder.",
                     "The approval is waiting for you on the phone.", "I asked the Finance bot; I'll let you know when it answers.",
                     "", "It's 24 degrees in Tokyo.",
                     String(repeating: "Here is the long answer with plenty of detail. ", count: 8) + "I'll keep it short."] {
            XCTAssertFalse(ActNow.onlyPromises(said), said)
        }
    }

    func testTheNoteAndTheNudgeSayWhatToDo() {
        XCTAssertTrue(ActNow.instructions.contains("Act, don't announce"))
        XCTAssertTrue(ActNow.nudge.contains("Do it now"))
        XCTAssertFalse(ActNow.nudge.contains("Poki"))
        XCTAssertEqual(ActNow.maxNudges, 2)
    }

    func testTheTimeIsGivenWithItsZone() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let date = Date(timeIntervalSince1970: 1_798_092_000) // 2026-12-24 06:00 UTC
        let now = ActNow.now(date, zone: zone)
        XCTAssertTrue(now.contains("Thursday 24 December 2026, 15:00"), now)
        XCTAssertTrue(now.contains("Asia/Tokyo, UTC+09:00"), now)
    }
}
