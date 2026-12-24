import XCTest
@testable import PokiCore

/// Screen Control off (the owner's switch in Ishoki's Settings, Dec 24 2026): look and do are refused
/// before anything reaches the phone, for every caller; on again, they reach it as before.
final class ScreenControlTests: XCTestCase {
    func testLookAndDoAreRefusedWithoutReachingThePhoneWhenScreenControlIsOff() async {
        let (core, wda, host) = makeCore()
        host.screenControl.value = false
        let read = await core.call("look", ["pane": "left"], session: "chat-task")
        XCTAssertTrue(read.isError)
        XCTAssertTrue(read.text.hasPrefix("not_sent: Ishoki is headless"), read.text)
        XCTAssertNil(read.jpeg)
        let act = await core.call("do", ["actions": [["tap": [100, 100]]]], session: "chat-task")
        XCTAssertTrue(act.isError)
        XCTAssertTrue(act.text.contains("Nothing was sent"), act.text)
        let outside = await core.call("look", ["pane": "left"], session: "outside-agent")
        XCTAssertTrue(outside.text.hasPrefix("not_sent: Ishoki is headless"), outside.text)
        XCTAssertTrue(wda.log.isEmpty, "nothing may reach the phone: \(wda.log.map(\.path))")
    }

    func testLookReachesThePhoneAgainWhenScreenControlIsBackOn() async {
        let (core, wda, host) = makeCore()
        host.screenControl.value = false
        _ = await core.call("look", ["pane": "left"], session: "chat-task")
        host.screenControl.value = true
        let read = await core.call("look", ["pane": "left"], session: "chat-task")
        XCTAssertFalse(read.text.contains("Ishoki is headless"), read.text)
        XCTAssertFalse(wda.log.isEmpty, "with Screen Control on, look asks the phone")
    }

    func testTheOwnersFastVoiceKeepsTheScreenWhileABotsTaskRunsHeadless() async {
        let (core, _, host) = makeCore()
        host.screenControl.value = false
        host.ownerScreenControl.value = true
        let chat = await core.call("look", ["pane": "left"], session: "chat-task")
        XCTAssertTrue(chat.text.hasPrefix("not_sent: Ishoki is headless"), chat.text)
        let voice = await core.fastVoiceTool("look", arguments: #"{"pane":"left"}"#)
        XCTAssertFalse(voice.text.contains("Ishoki is headless"), voice.text)
        host.ownerScreenControl.value = false
        let off = await core.fastVoiceTool("look", arguments: #"{"pane":"left"}"#)
        XCTAssertTrue(off.text.hasPrefix("not_sent: Ishoki is headless"), off.text)
    }
}
