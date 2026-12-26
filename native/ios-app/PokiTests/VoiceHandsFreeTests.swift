import AVFoundation
import XCTest
@testable import Poki

/// Hands-free talk (VoiceHandsFree): when something said ends the talk, and when it is a task or an
/// answer instead; the settings' defaults; the spoken-task note; the microphone options over music.
@MainActor
final class VoiceHandsFreeTests: XCTestCase {
    private func ends(_ text: String, asked: Bool = false) -> Bool {
        VoiceEndTalk.isEndRequest(text, ishokiAskedQuestion: asked)
    }

    func testGoodbyeAndStopListeningEndTheTalk() {
        for said in ["Goodbye", "goodbye.", "Bye!", "bye bye", "OK, goodbye", "Okay bye, thanks", "Stop listening",
                     "stop listening please", "Close the app", "close the app.", "Turn off", "Turn off the voice",
                     "Turn off voice command", "That's all", "That’s all for now", "I'm done", "We’re done, thank you",
                     "Goodbye Ishoki", "Ishoki, goodbye", "Bye, Ishoki", "Hey Ishoki stop listening", "That's it Ishoki",
                     "End the conversation", "go to sleep", "See you later"] {
            XCTAssertTrue(ends(said), said)
        }
    }

    func testGoodbyeInsideARequestIsATask() {
        for said in ["Text Sam goodbye", "Send a message to Mum saying goodbye", "Type goodbye", "Reply bye to Alex",
                     "Write see you later to Jo", "Say goodbye to the team on Slack", "What does goodbye mean in French",
                     "Play the song Goodbye", "Remind me to say goodbye to Sam tomorrow", "Close the Notes app",
                     "Turn off the lights", "Turn off Wi-Fi", "Stop the timer", "Is that all?", "Goodbye my lover goodbye my friend you have been the one",
                     "Close the app and open Maps"] {
            XCTAssertFalse(ends(said), said)
        }
    }

    func testABareGoodbyeAnsweringAQuestionIsTheAnswer() {
        // Ishoki asked "What should the message say?": a short reply is the message.
        XCTAssertFalse(ends("Goodbye", asked: true))
        XCTAssertFalse(ends("See you later", asked: true))
        XCTAssertFalse(ends("That's all", asked: true))
        // Still clear enough to end: said to Ishoki by name, or about the listening itself.
        XCTAssertTrue(ends("Goodbye Ishoki", asked: true))
        XCTAssertTrue(ends("Stop listening", asked: true))
        XCTAssertTrue(ends("Close the app", asked: true))
        XCTAssertTrue(VoiceEndTalk.asksQuestion("What should the message say?"))
        XCTAssertTrue(VoiceEndTalk.asksQuestion("要发给谁？"))
        XCTAssertFalse(VoiceEndTalk.asksQuestion("I sent it."))
        XCTAssertFalse(VoiceEndTalk.asksQuestion(nil))
    }

    func testNormalizing() {
        XCTAssertEqual(VoiceEndTalk.normalized("  That’s ALL,   for now!! "), "that's all for now")
        XCTAssertEqual(VoiceEndTalk.core("Okay, alright, goodbye then, thanks"), "goodbye then")
        XCTAssertEqual(VoiceEndTalk.core("OK bye please"), "bye")
        XCTAssertFalse(ends(""))
        XCTAssertFalse(ends("   "))
    }

    func testBothSwitchesAreOnUnlessTurnedOff() {
        let defaults = UserDefaults.standard
        let saved = (defaults.object(forKey: VoiceHandsFree.handsFreeKey), defaults.object(forKey: VoiceHandsFree.overMusicKey))
        defer {
            if let value = saved.0 { defaults.set(value, forKey: VoiceHandsFree.handsFreeKey) } else { defaults.removeObject(forKey: VoiceHandsFree.handsFreeKey) }
            if let value = saved.1 { defaults.set(value, forKey: VoiceHandsFree.overMusicKey) } else { defaults.removeObject(forKey: VoiceHandsFree.overMusicKey) }
        }
        defaults.removeObject(forKey: VoiceHandsFree.handsFreeKey)
        defaults.removeObject(forKey: VoiceHandsFree.overMusicKey)
        XCTAssertTrue(VoiceHandsFree.isOn())
        XCTAssertTrue(VoiceHandsFree.listensOverMusic())
        VoiceHandsFree.setOn(false)
        VoiceHandsFree.setListensOverMusic(false)
        XCTAssertFalse(VoiceHandsFree.isOn())
        XCTAssertFalse(VoiceHandsFree.listensOverMusic())
    }

    func testOverMusicTheMicrophoneMixesAndReachesTheCar() {
        let options = VoiceHandsFree.overMusicOptions
        XCTAssertTrue(options.contains(.mixWithOthers), "music goes on and does not stop Ishoki")
        XCTAssertTrue(options.contains(.allowBluetoothHFP))
        XCTAssertTrue(options.contains(.allowBluetoothA2DP))
        XCTAssertTrue(options.contains(.defaultToSpeaker))
        XCTAssertFalse(options.contains(.duckOthers), "the music is not held down the whole time")
    }

    func testASpokenTaskIsPlannedThroughAndAnsweredBriefly() {
        let note = VoiceHandsFree.spokenTaskNote
        XCTAssertTrue(note.contains("work out every step yourself"))
        XCTAssertTrue(note.contains("without asking the owner to tell you each step"))
        XCTAssertTrue(note.contains("read out loud"))
        XCTAssertFalse(note.contains("Poki"))
        XCTAssertLessThan(VoiceHandsFree.endOfRequestPause, VoiceHandsFree.longestRequest)
        XCTAssertLessThan(VoiceHandsFree.endOfRequestPause, .seconds(3))
    }

    func testFastVoiceSpeaksUnlessTurnedOffAndShortensItsReason() {
        let defaults = UserDefaults.standard
        let kept = defaults.object(forKey: VoiceHandsFree.fastVoiceSpeaksKey)
        defer { if let kept { defaults.set(kept, forKey: VoiceHandsFree.fastVoiceSpeaksKey) } else { defaults.removeObject(forKey: VoiceHandsFree.fastVoiceSpeaksKey) } }
        defaults.removeObject(forKey: VoiceHandsFree.fastVoiceSpeaksKey)
        XCTAssertTrue(VoiceHandsFree.fastVoiceSpeaks())
        VoiceHandsFree.setFastVoiceSpeaks(false)
        XCTAssertFalse(VoiceHandsFree.fastVoiceSpeaks())
        XCTAssertEqual(VoiceHandsFree.spokenReason("The **Send** button wasn't on screen. I looked twice."), "The Send button wasn't on screen.")
        XCTAssertEqual(VoiceHandsFree.spokenReason("   "), "I couldn't do that.")
        XCTAssertLessThanOrEqual(VoiceHandsFree.spokenReason(String(repeating: "word ", count: 80)).count, 160)
    }

    func testFastVoiceDropsOnlyItsOwnWordsComingBack() {
        var clock: TimeInterval = 100
        let speech = FastVoiceSpeech(now: { clock })
        XCTAssertFalse(speech.isEcho("Done"), "nothing said yet")
        speech.remember("Done.")
        XCTAssertTrue(speech.isEcho("done"))
        XCTAssertTrue(speech.isEcho("Done."))
        XCTAssertFalse(speech.isEcho("Open Maps"), "a new request is kept")
        XCTAssertFalse(speech.isEcho("Done, now open Maps"))
        XCTAssertFalse(speech.isEcho(""))
        clock += 10
        XCTAssertFalse(speech.isEcho("Done"), "long after, a \"done\" is the owner's")
    }

    func testFastVoiceDropsItsOwnChineseWordsComingBackToo() {
        var clock: TimeInterval = 100
        let speech = FastVoiceSpeech(now: { clock })
        // A Chinese answer has no spaces: each character is a unit, so a partial echo still matches.
        speech.remember("我已打开微信，并点了搜索。")
        XCTAssertTrue(speech.isEcho("我已打开"))
        XCTAssertTrue(speech.isEcho("并点了搜索"))
        XCTAssertFalse(speech.isEcho("打开抖音"))
        XCTAssertFalse(speech.isEcho("等等"))
        // A mixed answer: words stay whole, Chinese stays per character.
        speech.remember("Done. 已打开 Maps 应用。")
        XCTAssertTrue(speech.isEcho("已打开"))
        XCTAssertTrue(speech.isEcho("maps"))
        XCTAssertFalse(speech.isEcho("maps 高德"))
        clock += 60
        XCTAssertFalse(speech.isEcho("我已打开"), "long after, the same words are the owner's")
    }

    func testADictationIsNotHandsFreeUntilTheTalkSaysSo() {
        let dictation = Dictation()
        XCTAssertFalse(dictation.handsFree)
        XCTAssertFalse(dictation.overMusic)
        XCTAssertFalse(dictation.capturing)
        XCTAssertFalse(dictation.keepsMicrophone)
    }

    // MARK: The spoken result of a spoken request

    func testASpokenRequestSaysItsAnswerOrWhyNotNeverDoneWhenSomethingWentWrong() {
        let done = "Done."
        XCTAssertEqual(VoiceHandsFree.spokenResult(of: [], done: done), "Done.")
        XCTAssertEqual(VoiceHandsFree.spokenResult(of: [.poki("It's 21 degrees in Brisbane.")], done: done), "It's 21 degrees in Brisbane.")
        // The chat turned the request away or the model failed: the problem line is said, short, not "Done."
        XCTAssertEqual(VoiceHandsFree.spokenResult(of: [.note(.problem("Ishoki is working on a task for an agent. Try again when it’s done."))], done: done),
                       "Ishoki is working on a task for an agent.")
        XCTAssertEqual(VoiceHandsFree.spokenResult(of: [.note(.problem("**The model** did not answer. Try again."))], done: done), "The model did not answer.")
        // A promise followed by a failure is told as the failure, whichever came last.
        XCTAssertEqual(VoiceHandsFree.spokenResult(of: [.poki("On it."), .note(.problem("I could not reach your calendar."))], done: done), "I could not reach your calendar.")
        // A failure followed by an answer is told as the answer.
        XCTAssertEqual(VoiceHandsFree.spokenResult(of: [.note(.problem("Old failure.")), .poki("Sent.")], done: done), "Sent.")
        // Empty lines add nothing.
        XCTAssertEqual(VoiceHandsFree.spokenResult(of: [.poki("  "), .note(.problem(""))], done: done), "Done.")
        // Other entries (the owner's line, a plan, a waiting note) do not speak for the result.
        XCTAssertEqual(VoiceHandsFree.spokenResult(of: [.you("Open maps", delivered: true), .plan([]), .note(.waiting)], done: done), "Done.")
    }

    // MARK: A quiet room, and recognition that cannot work

    func testAQuietRoomListensOnAtOnceWhileQuickDeathsWaitThenEndTheTalk() {
        var rule = HandsFreeSilentEnds()
        // A request that lived a while is the normal silence: listen on at once, count cleared.
        XCTAssertEqual(rule.ended(.init(age: 41, errorDomain: nil, errorCode: nil)), .listenAgain(after: nil))
        XCTAssertEqual(rule.quickDeaths, 0)
        // Quick deaths count in a row: waits 0.3, 1, 2 and 4 s, then gives up, never spinning.
        XCTAssertEqual(rule.ended(.init(age: 0.2, errorDomain: "kAFAssistantErrorDomain", errorCode: 1101)), .listenAgain(after: .milliseconds(300)))
        XCTAssertEqual(rule.ended(.init(age: 0.2, errorDomain: "kLSRErrorDomain", errorCode: 300)), .listenAgain(after: .seconds(1)))
        XCTAssertEqual(rule.ended(.init(age: 1.9, errorDomain: nil, errorCode: nil)), .listenAgain(after: .seconds(2)))
        XCTAssertEqual(rule.ended(.init(age: 0.1, errorDomain: nil, errorCode: nil)), .listenAgain(after: .seconds(4)))
        XCTAssertEqual(rule.quickDeaths, 4)
        XCTAssertEqual(rule.ended(.init(age: 0.1, errorDomain: nil, errorCode: nil)), .giveUp)
        XCTAssertEqual(rule.quickDeaths, 0)
    }

    func testANormalEndOrHearingWordsResetsTheQuickDeathCount() {
        var rule = HandsFreeSilentEnds()
        _ = rule.ended(.init(age: 0.2, errorDomain: nil, errorCode: nil))
        _ = rule.ended(.init(age: 0.2, errorDomain: nil, errorCode: nil))
        XCTAssertEqual(rule.quickDeaths, 2)
        // "Failed to recognize any speech" (1110) is a quiet room, never counted.
        XCTAssertEqual(rule.ended(.init(age: 0.5, errorDomain: "kAFAssistantErrorDomain", errorCode: 1110)), .listenAgain(after: nil))
        XCTAssertEqual(rule.quickDeaths, 0)
        _ = rule.ended(.init(age: 0.2, errorDomain: nil, errorCode: nil))
        rule.heardWords()
        XCTAssertEqual(rule.quickDeaths, 0)
        // A request that lived 30 s resets it too.
        _ = rule.ended(.init(age: 0.2, errorDomain: nil, errorCode: nil))
        XCTAssertEqual(rule.ended(.init(age: 30, errorDomain: nil, errorCode: nil)), .listenAgain(after: nil))
        XCTAssertEqual(rule.quickDeaths, 0)
    }

    func testRecognitionThatCannotWorkEndsTheTalkAtOnceNotAfterFiveTries() {
        // Siri & Dictation off (201), on-device assets missing (102), not authorized (1700).
        for ended in [HandsFreeSilentEnds.Ended(age: 20, errorDomain: "kLSRErrorDomain", errorCode: 201),
                      .init(age: 20, errorDomain: "kLSRErrorDomain", errorCode: 102),
                      .init(age: 20, errorDomain: "kAFAssistantErrorDomain", errorCode: 1700)] {
            var rule = HandsFreeSilentEnds()
            XCTAssertEqual(rule.ended(ended), .giveUp, "\(ended.summary)")
            XCTAssertEqual(rule.quickDeaths, 0)
        }
        // Ishoki's own cancel of an earlier request arriving late is not a failure.
        var rule = HandsFreeSilentEnds()
        XCTAssertEqual(rule.ended(.init(age: 0.05, errorDomain: "kLSRErrorDomain", errorCode: 301)), .listenAgain(after: nil))
        XCTAssertEqual(rule.quickDeaths, 0)
    }

    func testTheGuardForASpokenAnswerWaitsLongerForLongerAnswers() {
        XCTAssertGreaterThanOrEqual(VoiceHandsFree.longestSpeech(for: "Done."), .seconds(30))
        XCTAssertLessThan(VoiceHandsFree.longestSpeech(for: "Done."), .seconds(36))
        XCTAssertGreaterThan(VoiceHandsFree.longestSpeech(for: String(repeating: "word ", count: 60)), .seconds(60))
    }

    func testMusicStartingDoesNotEndAHandsFreeTalkThatListensOverMusic() {
        XCTAssertTrue(VoiceModel.listensOn(over: .secondaryAudioSilencedBegan, dictationOverMusic: true))
        XCTAssertFalse(VoiceModel.listensOn(over: .secondaryAudioSilencedBegan, dictationOverMusic: false))
        XCTAssertFalse(VoiceModel.listensOn(over: .secondaryAudioSilencedBegan, dictationOverMusic: nil))
        // A call, Siri or an alarm takes the microphone away: that still ends it.
        XCTAssertFalse(VoiceModel.listensOn(over: .interruptionBegan(reason: nil), dictationOverMusic: true))
    }

    func testTheLiveTalkListensOverMusicWhenTheSwitchIsOn() {
        let saved = VoiceHandsFree.liveOverMusicUnderTest
        defer { VoiceHandsFree.liveOverMusicUnderTest = saved }
        // Tests check the giving-way unless they ask for the other.
        XCTAssertEqual(saved, false)
        XCTAssertFalse(VoiceHandsFree.liveListensOverMusic())
        XCTAssertFalse(VoiceHandsFree.liveOptions.contains(.mixWithOthers))

        VoiceHandsFree.liveOverMusicUnderTest = true
        XCTAssertTrue(VoiceHandsFree.liveListensOverMusic())
        XCTAssertTrue(VoiceHandsFree.liveOptions.contains(.mixWithOthers), "YouTube or Apple Music goes on and does not stop the talk")
        XCTAssertTrue(VoiceHandsFree.liveOptions.contains(.allowBluetoothHFP))

        // On the phone (no test override) it follows the owner's Listen Over Music switch, on by default.
        VoiceHandsFree.liveOverMusicUnderTest = nil
        XCTAssertEqual(VoiceHandsFree.liveListensOverMusic(), VoiceHandsFree.listensOverMusic())
    }

    func testOtherAudioStartingDoesNotEndALiveTalkThatListensOverMusic() {
        XCTAssertTrue(VoiceModel.listensOn(over: .secondaryAudioSilencedBegan, dictationOverMusic: nil, liveOverMusic: true))
        XCTAssertFalse(VoiceModel.listensOn(over: .secondaryAudioSilencedBegan, dictationOverMusic: nil, liveOverMusic: false))
        // A phone call takes the microphone away: that still ends or pauses it.
        XCTAssertFalse(VoiceModel.listensOn(over: .interruptionBegan(reason: nil), dictationOverMusic: nil, liveOverMusic: true))
    }

    @MainActor
    func testTheLiveSessionMixesWithOtherAudioWhenListeningOverMusic() throws {
        let saved = VoiceHandsFree.liveOverMusicUnderTest
        defer { VoiceHandsFree.liveOverMusicUnderTest = saved }
        VoiceHandsFree.liveOverMusicUnderTest = true
        let audio = AVAudioSession.sharedInstance()
        try VoiceSocketLink.configureMicrophoneAudioSession(audio, deactivateFirst: true)
        defer { try? audio.setActive(false) }
        XCTAssertEqual(audio.category, .playAndRecord)
        XCTAssertEqual(audio.mode, .voiceChat)
        XCTAssertTrue(audio.categoryOptions.contains(.mixWithOthers), "the Gemini talk's session must not stop, or be stopped by, other apps' audio")
    }
}
