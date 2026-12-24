import AVFoundation
import Foundation

/// Fast Voice's spoken result (VoiceHandsFree.fastVoiceSpeaks): "Done." or why it could not. The
/// microphone keeps listening while it speaks and Fast Voice has no echo cancellation, so what comes
/// back in its own words within a few seconds is dropped instead of being taken for a new request.
final class FastVoiceSpeech {
    private let speaker = AVSpeechSynthesizer()
    private var said: Set<String> = []
    private var quietUntil: TimeInterval = 0
    private let now: () -> TimeInterval

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
        // As Dictation's speaker: the system's own speech session, so Fast Voice's capture session is left as it is.
        speaker.usesApplicationAudioSession = false
    }

    func say(_ text: String) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        speaker.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: words)
        utterance.voice = AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
        remember(words)
        speaker.speak(utterance)
    }

    func stop() {
        speaker.stopSpeaking(at: .immediate)
    }

    /// Records the words and how long their echo may come back (about 15 characters a second, plus 3 s).
    func remember(_ words: String) {
        said = Self.words(words)
        quietUntil = now() + Double(words.count) / 15 + 3
    }

    /// What the microphone heard is only Ishoki's own last words coming back.
    func isEcho(_ heard: String) -> Bool {
        guard now() < quietUntil else { return false }
        let heardWords = Self.words(heard)
        return !heardWords.isEmpty && heardWords.isSubset(of: said)
    }

    static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'")).inverted)
            .filter { !$0.isEmpty })
    }
}
