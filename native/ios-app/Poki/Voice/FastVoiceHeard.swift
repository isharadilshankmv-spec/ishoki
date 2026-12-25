import AVFoundation
import Foundation

/// What is around the owner while Fast Voice listens, for telling their requests from everything else.
struct FastVoiceSurroundings: Equatable, Sendable {
    /// Music, a video, a podcast or navigation plays on this iPhone.
    var otherAudioPlaying = false
    /// The microphone is a car's or a Bluetooth headset's (hands-free): the road, the radio and the cabin
    /// come through with the owner's voice.
    var handsFreeRoute = false
    /// The owner's switch (VoiceHandsFree.needsNameOverOtherAudio): "Ishoki" first while other audio plays.
    var needsName = false

    static let quiet = FastVoiceSurroundings()

    /// Sound that is not the owner may come through as words.
    var noisy: Bool { otherAudioPlaying || handsFreeRoute }
}

/// The microphone Fast Voice hears through.
enum FastVoiceListeningRoute {
    /// A wired headset's microphone, right at the owner's mouth. The iPhone's own, a car's or a speaker's
    /// microphone hear the owner from further away (the owner, Dec 25 2026: "when it's connected to the
    /// car, its mic is through the actual stereo").
    @MainActor
    static func isNearField(_ session: AVAudioSession = .sharedInstance()) -> Bool {
        session.currentRoute.inputs.contains { $0.portType == .headsetMic }
    }

    /// A car's (CarPlay or Bluetooth hands-free) or a Bluetooth headset's microphone.
    @MainActor
    static func isHandsFree(_ session: AVAudioSession = .sharedInstance()) -> Bool {
        let handsFree: [AVAudioSession.Port] = [.carAudio, .bluetoothHFP]
        return session.currentRoute.inputs.contains { handsFree.contains($0.portType) }
    }
}

/// Tells a real request from the owner apart from noise, music or a voice in the background before Fast
/// Voice acts on it (the owner, Dec 25 2026: "listen to my voice only when there's noises around me",
/// "I really really don't want errors"). In a live call noise came through as "Ej.", "E...", "Letf.",
/// "That's the", "이" and "什麼?"; each one ran as a request and ended in an error.
///
/// Fast Voice only works the screen (open, tap, type, scroll, go back), so a request names something to
/// do or an app. What is left out stays out quietly: Ishoki just keeps listening.
enum FastVoiceHeard {
    enum Verdict: Equatable, Sendable {
        case request
        /// Not acted on. The reason is for the log only and never holds what was heard.
        case ignore(String)
    }

    /// Ishoki's name as the owner says it, and as speech recognition tends to write it.
    static let names: Set<String> = ["ishoki", "ishoky", "ishokey", "ishokie", "ishaki", "ishiki", "ichoki", "poki"]
    /// The name written as two words.
    static let splitNames: [[String]] = [["ish", "oki"], ["i", "shoki"], ["ish", "okie"], ["ishi", "ki"]]
    private static let greetings: Set<String> = ["hey", "hi", "hello", "ok", "okay", "yo"]

    /// What Fast Voice heard, judged before it runs, and before a partial result stops Ishoki talking
    /// or cancels the request it is running.
    static func judge(
        _ text: String,
        surroundings: FastVoiceSurroundings,
        languageHints: [String] = FastVoiceTranscriptionRequest.defaultLanguageHints()
    ) -> Verdict {
        let core = trimmed(text)
        guard core.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else {
            return .ignore("no words")
        }
        // Stop requests always count, however short ("stop", "停"), and whatever plays.
        if VoiceTaskRelationClassifier.isStopUtterance(core) { return .request }
        if isForeignScript(core, languageHints: languageHints) { return .ignore("another language") }
        let words = latinWords(core.lowercased())
        let hanCount = core.unicodeScalars.filter(isHan).count
        let hasDigits = core.unicodeScalars.contains { CharacterSet.decimalDigits.contains($0) }
        let named = startsWithName(words: words)

        if surroundings.needsName, surroundings.otherAudioPlaying, !named {
            return .ignore("no name over other audio")
        }

        let spoken = withoutName(words)
        if hanCount > 0 {
            // Chinese: one character, or a word that only fills a pause, is not a request.
            if hanCount + spoken.count <= 1, !hasDigits { return .ignore("fragment") }
            if hanFillers.contains(core) { return .ignore("filler") }
            return .request
        }
        if spoken.isEmpty {
            return hasDigits ? .request : .ignore("only a name or a greeting")
        }
        if spoken.allSatisfy(fillers.contains) { return hasDigits ? .request : .ignore("filler") }
        let commanding = spoken.contains(where: isCommandWord) || namesAnApp(spoken)
        if spoken.count <= 2 {
            return commanding || hasDigits ? .request : .ignore("fragment")
        }
        // In noise (music, a video, the car), only words that start like a request are the owner's;
        // anything else is the lyrics, the video or someone else talking. "The weather is lovely today"
        // is a lyric, not a request to open Weather. Said to Ishoki by name, it counts.
        if surroundings.noisy, !leadsWithRequest(spoken), !hasDigits, !named { return .ignore("background speech") }
        return .request
    }

    /// Polite lead-ins a request may start with ("please open…", "can you scroll…", "I want to …").
    private static let leadIns: Set<String> = [
        "please", "pls", "can", "could", "would", "will", "you", "just", "hey", "ok", "okay",
        "i", "i'm", "im", "want", "wanna", "need", "to", "let's", "lets", "me", "us",
    ]

    /// Whether the words start with what to do or an app's name, after a polite lead-in: "open YouTube",
    /// "please play jazz", "I want to scroll down", "YouTube". Not "the weather is lovely today".
    private static func leadsWithRequest(_ words: [String]) -> Bool {
        var index = words.startIndex
        while index < words.endIndex, leadIns.contains(words[index]) { index += 1 }
        guard index < words.endIndex else { return false }
        let first = words[index]
        return isCommandWord(first) || namesAnApp([first])
    }

    /// Whether the name comes first ("Ishoki, open YouTube", "hey Ishoki ...").
    static func startsWithName(words: [String]) -> Bool {
        var rest = words[...]
        if let first = rest.first, greetings.contains(first) { rest = rest.dropFirst() }
        guard let first = rest.first else { return false }
        return names.contains(first) || splitNames.contains { rest.starts(with: $0) }
    }

    /// The words without a leading greeting and Ishoki's name, wherever the name is said.
    static func withoutName(_ words: [String]) -> [String] {
        var rest = words[...]
        if startsWithName(words: words) {
            if let first = rest.first, greetings.contains(first) { rest = rest.dropFirst() }
            if let split = splitNames.first(where: { rest.starts(with: $0) }) {
                rest = rest.dropFirst(split.count)
            } else {
                rest = rest.dropFirst()
            }
        }
        return rest.filter { !names.contains($0) }
    }

    // MARK: - Words

    private static let edge = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: ".。,，!！?？;；:：、…\"'“”‘’()（）-–—"))

    static func trimmed(_ text: String) -> String {
        var core = text.trimmingCharacters(in: edge)
        while core.hasSuffix("...") { core = String(core.dropLast(3)).trimmingCharacters(in: edge) }
        return core
    }

    static func latinWords(_ lowered: String) -> [String] {
        lowered.replacingOccurrences(of: "\u{2019}", with: "'")
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'")).inverted)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "'")) }
            .filter { word in !word.isEmpty && word.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) && !isHan($0) }) }
    }

    /// Words that only fill a pause or carry no request on their own.
    static let fillers: Set<String> = [
        "um", "umm", "uh", "uhh", "uh-huh", "hmm", "hm", "mm", "mmm", "ah", "eh", "er", "oh", "ooh", "huh",
        "the", "a", "an", "and", "or", "so", "but", "that", "that's", "thats", "this", "it", "it's", "its", "is",
        "was", "of", "to", "in", "on", "i", "you", "yeah", "yes", "yep", "no", "nope", "well",
        "okay", "ok", "hey", "hi", "hello", "thanks", "thank", "please", "sorry", "what", "wow", "cool", "nice",
    ]

    private static let hanFillers: Set<String> = [
        "嗯", "嗯嗯", "啊", "哦", "噢", "呃", "额", "欸", "诶", "哈", "哈哈", "什么", "什麼", "啥", "是吗", "是嗎",
        "对", "對", "好", "好的", "是", "那个", "那個",
    ]

    /// Words that ask for something to be done on the phone.
    static let commandWords: Set<String> = [
        "open", "launch", "start", "go", "goto", "tap", "click", "press", "push", "hit", "type", "write", "enter",
        "text", "message", "msg", "call", "ring", "dial", "email", "mail", "send", "reply", "answer", "search",
        "find", "look", "show", "turn", "switch", "set", "make", "take", "add", "remove", "delete", "clear", "select",
        "choose", "pick", "swipe", "scroll", "read", "watch", "play", "pause", "resume", "stop", "skip", "next",
        "previous", "back", "home", "close", "exit", "quit", "cancel", "undo", "redo", "like", "share", "save",
        "copy", "paste", "zoom", "lock", "refresh", "reload", "follow", "subscribe", "comment", "post", "upload",
        "download", "install", "update", "navigate", "directions", "order", "book", "buy", "pay", "check", "mute",
        "unmute", "volume", "louder", "quieter", "screenshot", "continue", "again", "more", "up", "down", "left",
        "right", "top", "bottom", "first", "second", "third", "last", "new", "create", "compose", "edit", "change",
        "rename", "move", "drag", "hold", "long", "double", "toggle", "enable", "disable", "connect", "join",
        "leave", "accept", "decline", "allow", "deny", "confirm", "submit", "done", "finish", "remind", "schedule",
        "note", "record", "photo", "picture", "selfie", "video", "camera", "timer", "alarm", "wifi", "bluetooth",
        "brightness", "flashlight", "torch", "translate", "calculate", "plus", "minus", "times", "divided",
        "see", "view", "visit", "browse", "google", "listen", "fill", "sign", "login", "draft", "tell", "ask",
        "contact", "notification", "airplane", "battery",
    ]

    /// A command word, also with an ending ("messages", "opened", "tapping").
    static func isCommandWord(_ word: String) -> Bool {
        commandWords.contains(word) || stems(of: word).contains(where: commandWords.contains)
    }

    /// The word without a common ending: "messages" → "message", "opened" → "open", "tapping" → "tap".
    static func stems(of word: String) -> [String] {
        var out: [String] = []
        func add(_ stem: String) { if stem.count >= 2 { out.append(stem) } }
        if word.hasSuffix("'s") { add(String(word.dropLast(2))) }
        if word.hasSuffix("es") { add(String(word.dropLast(2))) }
        if word.hasSuffix("s") { add(String(word.dropLast())) }
        for ending in ["ing", "ed"] where word.hasSuffix(ending) {
            let base = String(word.dropLast(ending.count))
            add(base)
            add(base + "e")
            if base.count >= 3, let last = base.last, base.dropLast().last == last { add(String(base.dropLast())) }
        }
        return out
    }

    /// An app named in the words ("YouTube", "Google Maps").
    static func namesAnApp(_ words: [String]) -> Bool {
        for (index, word) in words.enumerated() {
            if KnownApps.find(word) != nil || FastVoiceFastPath.resolveAppBundleID(word) != nil { return true }
            if index + 1 < words.count {
                let pair = word + " " + words[index + 1]
                if KnownApps.find(pair) != nil || FastVoiceFastPath.resolveAppBundleID(pair) != nil { return true }
            }
        }
        return false
    }

    // MARK: - Scripts

    private static func isHan(_ scalar: Unicode.Scalar) -> Bool {
        (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
            || (0xF900...0xFAFF).contains(scalar.value) || (0x20000...0x2FA1F).contains(scalar.value)
    }

    private enum Script { case latin, han, kana, hangul, cyrillic, other }

    private static func script(of scalar: Unicode.Scalar) -> Script? {
        guard CharacterSet.letters.contains(scalar) else { return nil }
        let value = scalar.value
        if value < 0x0250 || (0x1E00...0x1EFF).contains(value) { return .latin }
        if isHan(scalar) { return .han }
        if (0x3040...0x30FF).contains(value) || (0x31F0...0x31FF).contains(value) { return .kana }
        if (0xAC00...0xD7AF).contains(value) || (0x1100...0x11FF).contains(value) || (0x3130...0x318F).contains(value) {
            return .hangul
        }
        if (0x0400...0x052F).contains(value) { return .cyrillic }
        return .other
    }

    private static let cyrillicLanguages: Set<String> = ["ru", "uk", "be", "bg", "sr", "mk", "kk"]
    /// Languages whose script is judged above; any other hint (Arabic, Thai, Hindi, ...) allows every
    /// other script, as it cannot be told apart here.
    private static let judgedLanguages: Set<String> = cyrillicLanguages.union(["en", "zh", "ja", "ko"])

    /// Mostly letters of a language the owner does not speak to Ishoki (noise came through as "이").
    static func isForeignScript(_ text: String, languageHints: [String]) -> Bool {
        let hints = Set(languageHints.map { String($0.lowercased().prefix(2)) })
        var allowed: Set<Script> = [.latin]
        if hints.contains("zh") || hints.contains("ja") { allowed.insert(.han) }
        if hints.contains("ja") { allowed.insert(.kana) }
        if hints.contains("ko") { allowed.insert(.hangul) }
        if !hints.isDisjoint(with: cyrillicLanguages) { allowed.insert(.cyrillic) }
        if !hints.subtracting(judgedLanguages).isEmpty { allowed.insert(.other) }
        var letters = 0
        var foreign = 0
        for scalar in text.unicodeScalars {
            guard let kind = script(of: scalar) else { continue }
            letters += 1
            if !allowed.contains(kind) { foreign += 1 }
        }
        return letters > 0 && foreign * 2 > letters
    }
}
