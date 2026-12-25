import XCTest
@testable import Poki

/// What Fast Voice acts on and what it leaves alone (FastVoiceHeard): noise, a video, music or the
/// road through a car's microphone is not a request; the owner's requests always are (the owner,
/// Dec 25 2026: "listen to my voice only when there's noises around me", "I really really don't want
/// errors"). Before this, every partial cancelled the running request and every final ran as one.
@MainActor
final class FastVoiceHeardTests: XCTestCase {
    private let quiet = FastVoiceSurroundings.quiet
    private let music = FastVoiceSurroundings(otherAudioPlaying: true)
    private let car = FastVoiceSurroundings(handsFreeRoute: true)
    private let english = ["en", "zh"]

    private func isRequest(_ text: String, _ surroundings: FastVoiceSurroundings = .quiet) -> Bool {
        FastVoiceHeard.judge(text, surroundings: surroundings, languageHints: english) == .request
    }

    func testNoiseHeardInALiveCallIsNotARequest() {
        // Transcribed from background sound while Fast Voice listened over noise.
        for noise in ["Ej.", "E...", "Letf.", "That's the", "이", "什麼?", "eh", "uh", "hmm", "the", "that's",
                      "...", "—", "  ", "yeah", "oh", "um,", "you", "is it", "what?", "huh?"] {
            for surroundings in [quiet, music, car] {
                XCTAssertFalse(isRequest(noise, surroundings), "\(noise) in \(surroundings)")
            }
        }
    }

    func testTheOwnerRequestsAreHeard() {
        // Short requests, also a single Chinese word and one said over music or in the car.
        for request in ["stop", "停", "停一下", "back", "打开", "打开微信", "open YouTube", "Ishoki open YouTube",
                        "hey Ishoki, open Notes", "tap and send", "算五", "scroll down", "type hello", "go home",
                        "turn on the flashlight", "search for flights", "韩文", "播放音乐"] {
            XCTAssertTrue(isRequest(request, music), "\(request) over music")
            XCTAssertTrue(isRequest(request, car), "\(request) in the car")
        }
    }

    func testBackgroundSpeechOverMusicOrInTheCarIsLeftAlone() {
        // Full sentences that ask for nothing on the phone: lyrics, a video, a passenger. "Weather" is
        // the Weather app's name, but the sentence does not start with it or a command.
        for speech in ["the weather is lovely today", "I really love this song", "we were talking about it",
                       "it was a very long day", "I think that is really nice"] {
            XCTAssertTrue(isRequest(speech, quiet), "\(speech) in a quiet room counts")
            XCTAssertFalse(isRequest(speech, music), "\(speech) over music")
            XCTAssertFalse(isRequest(speech, car), "\(speech) in the car")
            XCTAssertTrue(isRequest("Ishoki \(speech)", music), "\(speech) said to Ishoki by name")
            XCTAssertTrue(isRequest("hey Ishoki, \(speech)", car), "\(speech) said to Ishoki by name in the car")
        }
        // Said to Ishoki with a polite lead-in or the app first, a request still counts over music.
        for request in ["please open YouTube", "can you open YouTube", "I want to open YouTube",
                        "just scroll down", "YouTube", "Weather"] {
            XCTAssertTrue(isRequest(request, music), "\(request) over music")
        }
    }

    func testWithIshokiFirstOverOtherAudioOnlyTheNameCounts() {
        let named = FastVoiceSurroundings(otherAudioPlaying: true, needsName: true)
        XCTAssertFalse(isRequest("open YouTube", named))
        XCTAssertFalse(isRequest("打开微信", named))
        XCTAssertTrue(isRequest("Ishoki open YouTube", named))
        XCTAssertTrue(isRequest("hey Ishoki, open YouTube", named))
        XCTAssertTrue(isRequest("打开微信 Ishoki", named), "the name anywhere counts")
        // Stop requests always count, however short.
        XCTAssertTrue(isRequest("stop", named))
        XCTAssertTrue(isRequest("停", named))
        XCTAssertTrue(isRequest("停一下", named))
        // Only while other audio plays: in a quiet room the switch changes nothing.
        let quietNamed = FastVoiceSurroundings(otherAudioPlaying: false, needsName: true)
        XCTAssertTrue(isRequest("open YouTube", quietNamed))
        XCTAssertTrue(isRequest("打开微信", quietNamed))
    }

    func testFragmentsFillersAndOnlyANameAreNotRequests() {
        for fragment in ["好", "嗯", "啊", "Ishoki", "hey Ishoki", "Ishoki?", "the", "Ishoki Ishoki"] {
            XCTAssertFalse(isRequest(fragment), fragment)
        }
        XCTAssertTrue(isRequest("好，打开微信"), "a real request with a filler in it counts")
    }

    func testAWordWithDigitsIsKept() {
        XCTAssertTrue(isRequest("5"))
        XCTAssertTrue(isRequest("type 42", music))
        XCTAssertTrue(isRequest("第二个", car))
    }

    func testANoiseInAnotherScriptIsLeftAlone() {
        XCTAssertFalse(isRequest("이", car))
        XCTAssertFalse(isRequest("ありがとう", music), "Japanese kana on an English and Chinese iPhone")
        XCTAssertFalse(isRequest("привет", music))
        // On a Japanese iPhone kana is expected, not another script.
        XCTAssertFalse(FastVoiceHeard.isForeignScript("ありがとう", languageHints: ["ja"]))
        XCTAssertTrue(FastVoiceHeard.isForeignScript("ありがとう", languageHints: ["en", "zh"]))
    }

    func testSurroundingsAreNoisyOverMusicOrInTheCar() {
        XCTAssertFalse(FastVoiceSurroundings.quiet.noisy)
        XCTAssertTrue(FastVoiceSurroundings(otherAudioPlaying: true).noisy)
        XCTAssertTrue(FastVoiceSurroundings(handsFreeRoute: true).noisy)
        XCTAssertFalse(FastVoiceSurroundings(needsName: true).noisy)
    }
}
