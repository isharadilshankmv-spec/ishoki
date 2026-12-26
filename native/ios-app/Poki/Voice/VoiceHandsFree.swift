import AVFoundation
import Foundation

/// Hands-free talk (the owner, Dec 24 2026: "I would like to talk to it even though the music is playing
/// in the background", "when I say goodbye ... it stops", "figure out the steps"). Settings › Voice
/// Interaction holds the two switches; both are on unless the owner turns them off.
enum VoiceHandsFree {
    static let handsFreeKey = "voice.handsFree.enabled"
    static let overMusicKey = "voice.overMusic.enabled"

    /// Dictation listens by itself: a pause sends what was said, and after the answer it listens again,
    /// until the owner says goodbye (or stops the talk). Off: hold the button to talk, as before.
    static func isOn(in storage: PokiStorage = .live) -> Bool {
        storage.defaults.object(forKey: handsFreeKey) as? Bool ?? true
    }

    static func setOn(_ on: Bool, in storage: PokiStorage = .live) {
        storage.defaults.set(on, forKey: handsFreeKey)
    }

    /// The microphone stays on while music, a podcast or navigation plays: the session mixes with the
    /// other audio instead of stopping it or giving way to it, and voice processing picks the owner's
    /// voice out of it. Off: Ishoki gives the microphone back when other audio starts, as before.
    static func listensOverMusic(in storage: PokiStorage = .live) -> Bool {
        storage.defaults.object(forKey: overMusicKey) as? Bool ?? true
    }

    static func setListensOverMusic(_ on: Bool, in storage: PokiStorage = .live) {
        storage.defaults.set(on, forKey: overMusicKey)
    }

    /// The live talk (Standard Voice: the realtime connection, its opening microphone, the Gemini socket)
    /// follows the same switch (the owner, Dec 26 2026: "when I'm playing music, the microphone turns
    /// off", "it should ignore the music and listen to me ... anything except a phone call"): its
    /// session mixes with YouTube, Apple Music or a podcast, and other audio starting or playing neither
    /// ends the talk nor keeps its microphone from coming back. A call, Siri or an alarm still takes it.
    static func liveListensOverMusic() -> Bool { liveOverMusicUnderTest ?? listensOverMusic() }

    /// Unit tests check the giving-way (the switch off) unless a test sets this to true. A test run is
    /// told by its environment, as elsewhere in the app, never by XCTest's classes being loaded: on the
    /// phone Ishoki loads XCTest's own frameworks for its automation, and the class would be there.
    nonisolated(unsafe) static var liveOverMusicUnderTest: Bool? =
        ProcessInfo.processInfo.environment["XCTestBundlePath"] != nil ? false : nil

    /// The session's options for a live talk: mixable over music, or the earlier ones.
    static var liveOptions: AVAudioSession.CategoryOptions {
        liveListensOverMusic() ? overMusicOptions : [.defaultToSpeaker, .allowBluetoothHFP]
    }

    static let fastVoiceSpeaksKey = "voice.fastVoiceSpeaks.enabled"

    /// Fast Voice says what came of each request (what it did, such as "Opened YouTube and tapped
    /// “Search”.", or why not), on unless turned off (the owner, Dec 24 2026: "fast voice ... does
    /// things, but it doesn't really talk to me"; Dec 25: "instead of done, say what happened").
    static func fastVoiceSpeaks(in storage: PokiStorage = .live) -> Bool {
        storage.defaults.object(forKey: fastVoiceSpeaksKey) as? Bool ?? true
    }

    static func setFastVoiceSpeaks(_ on: Bool, in storage: PokiStorage = .live) {
        storage.defaults.set(on, forKey: fastVoiceSpeaksKey)
    }

    static let needsNameKey = "voice.needsNameOverOtherAudio.enabled"

    /// While music, a video or a podcast plays on the iPhone, Fast Voice acts only on what starts with
    /// "Ishoki", so the voices in a video are left alone (the owner, Dec 25 2026: "listen to my voice
    /// only when there's noises around me"). Stop requests always count. Off unless turned on.
    static func needsNameOverOtherAudio(in storage: PokiStorage = .live) -> Bool {
        storage.defaults.object(forKey: needsNameKey) as? Bool ?? false
    }

    static func setNeedsNameOverOtherAudio(_ on: Bool, in storage: PokiStorage = .live) {
        storage.defaults.set(on, forKey: needsNameKey)
    }

    /// What Fast Voice says for a request that could not be done: the first sentence of the reason, short.
    static func spokenReason(_ reason: String) -> String {
        let flat = reason.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !flat.isEmpty else { return "I couldn't do that." }
        var sentence = flat
        if let end = flat.firstIndex(where: { ".!?。！？".contains($0) }) { sentence = String(flat[...end]) }
        if sentence.count > 160 { sentence = String(sentence.prefix(157)) + "…" }
        return sentence
    }

    /// How long the owner may pause before what they said is sent.
    static let endOfRequestPause: Duration = .milliseconds(1600)
    /// One request is sent at the latest after this long, even if words keep coming (music with singing).
    static let longestRequest: Duration = .seconds(40)
    /// A task still running after this long gets one short "on it", so the owner knows it was heard.
    static let workingNoticeAfter: Duration = .seconds(8)

    static let workingNotice = "On it. This may take a little while."
    static let endedNotice = "Okay, I've stopped listening."

    /// Added to the chat's instructions for a task the owner spoke.
    static let spokenTaskNote = """
        Voice: the owner said this out loud to Ishoki, perhaps while driving, and your final answer is read out loud. \
        Treat it as one whole task: work out every step yourself and carry it through to the end in one go, with every tool you have \
        (the phone tools, the web, the connectors and the owner's bots through Ish Bots), without asking the owner to tell you each step. \
        Stop to ask only when something essential is missing or an approval is needed. End with a short spoken answer: one to three \
        plain sentences, no lists, links, tables or formatting.
        """

    /// The session the microphone uses while hands-free talk listens over other audio: mixable (the music
    /// goes on and is neither stopped nor stops Ishoki), Bluetooth and the car allowed, voice chat mode so
    /// voice processing (echo and noise reduction, Voice Isolation when chosen) applies.
    static let overMusicOptions: AVAudioSession.CategoryOptions = [.mixWithOthers, .defaultToSpeaker, .allowBluetoothHFP, .allowBluetoothA2DP]

    /// Voice processing for a microphone that listens over music: other audio dips only a little, and
    /// only while someone speaks (advanced ducking), instead of staying quiet the whole time.
    static func configureVoiceProcessing(_ input: AVAudioInputNode) {
        input.voiceProcessingOtherAudioDuckingConfiguration =
            AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: true, duckingLevel: .min)
    }

    /// What Standard Voice says once a spoken request has ended, from what the chat added for it: Ishoki's
    /// answer; when the request did not run or failed (the chat's problem line: a bot's task is under way,
    /// the model did not answer), why, in a short sentence; `done` only when the chat added neither.
    /// Whichever of the two came last counts, so a promise followed by a failure is told as the failure
    /// (the owner, Dec 24 2026: "it gets done rather than ... oh yeah right I'm doing this but it's never doing it").
    static func spokenResult(of added: [ChatEntry.Kind], done: String) -> String {
        for kind in added.reversed() {
            switch kind {
            case .poki(let text) where !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
                return text
            case .note(.problem(let why)) where !why.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
                return spokenReason(why)
            default:
                continue
            }
        }
        return done
    }

    /// A spoken request made while a bot's task is under way waits this long for it (bots' tasks are
    /// short and never use the screen), instead of being turned away at once.
    static let botTaskWait: Duration = .seconds(90)
    /// Said once when that wait lasts longer than a moment.
    static let botTaskWaitNotice = "One moment, I'm finishing something for your bots."
    static let botTaskWaitNoticeAfter: Duration = .seconds(2)

    /// How long Ishoki's answer may take to say before the talk stops waiting to hear that it finished
    /// and listens again by itself: generous (about eight characters a second, and half a minute more),
    /// because listening again cuts off whatever is still being said.
    static func longestSpeech(for text: String) -> Duration {
        .seconds(30 + text.count / 8)
    }

    /// The microphone mode the owner chose in Control Center, in words for Settings.
    static var microphoneModeName: String {
        switch AVCaptureDevice.preferredMicrophoneMode {
        case .voiceIsolation: return "Voice Isolation"
        case .wideSpectrum: return "Wide Spectrum"
        case .standard: return "Standard"
        @unknown default: return "Standard"
        }
    }
}

/// Hands-free: what the talk does when a recognition request ends by itself without any words.
///
/// A quiet room is normal: iOS ends a silent request after a while and the talk listens on with a new
/// one, for as long as the owner stays quiet. Only requests that die at once, again and again, mean that
/// speech recognition is off or out of reach: then the talk waits a little longer each time, and after
/// `limit` of them in a row it ends and says why, instead of spinning. When iOS says outright that
/// recognition cannot work (Siri & Dictation off, the on-device model missing, not allowed), it ends at once.
struct HandsFreeSilentEnds: Equatable {
    /// How a request ended: how long it lived, and iOS's error when it gave one.
    struct Ended: Equatable {
        var age: TimeInterval = 0
        var errorDomain: String?
        var errorCode: Int?

        /// "Failed to recognize any speech" (Apple's table for SFSpeechRecognitionTask.error): a quiet room.
        var noSpeech: Bool { errorDomain == "kAFAssistantErrorDomain" && errorCode == 1110 }
        /// Speech recognition cannot work until the owner changes something: Siri & Dictation is off (201),
        /// the on-device assets are not installed (102), or the request is not authorized (1700).
        var permanent: Bool {
            (errorDomain == "kLSRErrorDomain" && (errorCode == 201 || errorCode == 102))
                || (errorDomain == "kAFAssistantErrorDomain" && errorCode == 1700)
        }
        /// Ishoki's own cancel of an earlier request, arriving late (301).
        var cancelled: Bool { errorDomain == "kLSRErrorDomain" && errorCode == 301 }
        /// For the log: "0.4 s, kAFAssistantErrorDomain 1101" or "41.0 s, no error".
        var summary: String {
            let seconds = String(format: "%.1f s", age)
            guard let errorDomain, let errorCode else { return seconds + ", no error" }
            return "\(seconds), \(errorDomain) \(errorCode)"
        }
    }

    enum Verdict: Equatable {
        /// Listen again: at once (nil), or after a short wait.
        case listenAgain(after: Duration?)
        /// The talk ends, with why on screen.
        case giveUp
    }

    /// A request that lived at least this long ended normally, however silent it was.
    static let quickDeath: TimeInterval = 2
    /// This many quick deaths in a row end the talk.
    static let limit = 5
    /// The wait before listening again after the first, second, third and fourth quick death.
    static let waits: [Duration] = [.milliseconds(300), .seconds(1), .seconds(2), .seconds(4)]

    private(set) var quickDeaths = 0

    /// A request heard words: recognition works, so the count starts over.
    mutating func heardWords() { quickDeaths = 0 }

    /// A request ended by itself with no words.
    mutating func ended(_ ended: Ended) -> Verdict {
        if ended.permanent {
            quickDeaths = 0
            return .giveUp
        }
        guard ended.age < Self.quickDeath, !ended.noSpeech, !ended.cancelled else {
            quickDeaths = 0
            return .listenAgain(after: nil)
        }
        quickDeaths += 1
        if quickDeaths >= Self.limit {
            quickDeaths = 0
            return .giveUp
        }
        return .listenAgain(after: Self.waits[min(quickDeaths - 1, Self.waits.count - 1)])
    }
}

/// Whether something the owner said means "stop listening". Only the whole utterance counts, so
/// "text Sam goodbye" or "type see you later" are tasks, and a bare "goodbye" right after Ishoki asked a
/// question (what should the message say?) is the answer, not the end. Ending only turns the voice off;
/// Ishoki itself stays open.
enum VoiceEndTalk {
    /// End the talk whenever they are said on their own.
    static let explicitPhrases: Set<String> = [
        "stop listening", "you can stop listening", "stop listening to me", "quit listening",
        "turn off", "turn it off", "turn yourself off", "switch off", "switch yourself off",
        "turn off voice", "turn off the voice", "turn voice off", "turn the voice off", "voice off",
        "turn off listening", "turn listening off", "turn off the mic", "turn off the microphone", "mic off",
        "close the app", "close app", "close the voice", "close voice", "close voice command", "close the voice command",
        "turn off voice command", "turn off the voice command", "stop voice command", "stop the voice command",
        "end the conversation", "end conversation", "end the talk", "end talk", "end voice", "end the voice",
        "stop the voice", "stop voice", "stop the conversation", "go to sleep", "sleep now",
        "ishoki off", "turn off ishoki", "turn ishoki off", "close ishoki", "stop ishoki", "bye ishoki", "goodbye ishoki",
        "good bye ishoki", "bye bye ishoki", "see you ishoki", "thanks ishoki that's all", "that's all ishoki",
        "poki off", "bye poki", "goodbye poki",
    ]

    /// End the talk only when Ishoki is not waiting for an answer.
    static let farewellPhrases: Set<String> = [
        "goodbye", "good bye", "bye", "bye bye", "bye for now", "see you", "see ya", "see you later", "later",
        "talk later", "talk to you later", "catch you later", "that's all", "that is all", "that's it", "that is it",
        "i'm done", "i am done", "we're done", "we are done", "all done", "nothing else", "that's all for now",
        "that's it for now", "that will be all", "that'll be all", "no that's all", "no that's it", "no thanks that's all",
        "thanks that's all", "thank you that's all", "okay that's all", "ok that's all", "good night", "goodnight",
    ]

    private static let leadingFillers = ["okay", "ok", "alright", "all right", "right", "well", "hey", "so", "um", "uh", "oh"]
    // Longer fillers first: "for now" before "now".
    private static let trailingFillers = ["please", "thank you", "thanks", "for now", "now", "mate", "buddy"]

    /// The words as one lowercase line: punctuation dropped (apostrophes kept), spaces collapsed,
    /// curly apostrophes made straight.
    static func normalized(_ text: String) -> String {
        let straight = text.lowercased().replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "‘", with: "'")
        let kept = straight.unicodeScalars.map { scalar -> Character in
            if CharacterSet.alphanumerics.contains(scalar) || scalar == "'" { return Character(scalar) }
            return " "
        }
        return String(kept).split(separator: " ").joined(separator: " ")
    }

    /// Fillers off both ends ("okay, goodbye then thanks" → "goodbye then" stays a different phrase).
    static func core(_ text: String) -> String {
        var words = normalized(text)
        var changed = true
        while changed {
            changed = false
            for filler in leadingFillers where words.hasPrefix(filler + " ") {
                words = String(words.dropFirst(filler.count + 1)); changed = true
            }
            for filler in trailingFillers where words.hasSuffix(" " + filler) {
                words = String(words.dropLast(filler.count + 1)); changed = true
            }
        }
        return words
    }

    private static let names = ["ishoki", "poki"]

    static func isEndRequest(_ text: String, ishokiAskedQuestion: Bool) -> Bool {
        let said = core(text)
        guard !said.isEmpty, said.split(separator: " ").count <= 7 else { return false }
        if explicitPhrases.contains(said) { return true }
        // Said to Ishoki by name ("Ishoki, goodbye", "that's all, Ishoki"): meant for it, so it ends.
        for name in names {
            var rest: String?
            if said.hasPrefix(name + " ") { rest = String(said.dropFirst(name.count + 1)) }
            else if said.hasSuffix(" " + name) { rest = String(said.dropLast(name.count + 1)) }
            if let rest {
                let unnamed = core(rest)
                if explicitPhrases.contains(unnamed) || farewellPhrases.contains(unnamed) { return true }
            }
        }
        return !ishokiAskedQuestion && farewellPhrases.contains(said)
    }

    /// Ishoki's last words asked the owner something, so a short reply answers it.
    static func asksQuestion(_ reply: String?) -> Bool {
        guard let reply = reply?.trimmingCharacters(in: .whitespacesAndNewlines), !reply.isEmpty else { return false }
        return reply.hasSuffix("?") || reply.hasSuffix("？")
    }
}
