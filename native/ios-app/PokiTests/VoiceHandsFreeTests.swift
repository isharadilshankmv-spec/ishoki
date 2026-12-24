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

    func testADictationIsNotHandsFreeUntilTheTalkSaysSo() {
        let dictation = Dictation()
        XCTAssertFalse(dictation.handsFree)
        XCTAssertFalse(dictation.overMusic)
        XCTAssertFalse(dictation.capturing)
        XCTAssertFalse(dictation.keepsMicrophone)
    }
}
