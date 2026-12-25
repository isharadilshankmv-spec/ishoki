import AVFoundation
import Foundation

/// 16-bit mono PCM from one sample rate to another by linear interpolation, carried across chunks so no
/// click falls between them. OpenAI's realtime transcription takes only 24 kHz; Fast Voice captures 16 kHz.
struct PCM16Resampler {
    let inputRate: Int
    let outputRate: Int
    /// The next output sample's index in the whole stream.
    private var outputIndex: Int64 = 0
    /// Input samples in the chunks before this one.
    private var consumed: Int64 = 0
    /// The last input sample of the chunk before, for an output sample that falls between two chunks.
    private var previous: Int16 = 0

    init(from inputRate: Int, to outputRate: Int) {
        self.inputRate = max(1, inputRate)
        self.outputRate = max(1, outputRate)
    }

    mutating func process(_ pcm16LE: Data) -> Data {
        let count = pcm16LE.count / 2
        guard count > 0 else { return Data() }
        let samples: [Int16] = pcm16LE.withUnsafeBytes { raw in
            (0..<count).map { Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) }
        }
        var output: [Int16] = []
        output.reserveCapacity(count * outputRate / inputRate + 2)
        let lastIndex = consumed + Int64(count) - 1
        let inRate = Int64(inputRate)
        let outRate = Int64(outputRate)
        while true {
            let position = outputIndex * inRate
            let index = position / outRate
            let remainder = position % outRate
            // Wait for the next chunk when this sample needs an input sample it does not have yet.
            if index > lastIndex || (remainder != 0 && index + 1 > lastIndex) { break }
            let first = index < consumed ? previous : samples[Int(index - consumed)]
            if remainder == 0 {
                output.append(first)
            } else {
                let second = samples[Int(index + 1 - consumed)]
                let fraction = Double(remainder) / Double(outRate)
                let value = Double(first) + (Double(second) - Double(first)) * fraction
                output.append(Int16(clamping: Int(value.rounded())))
            }
            outputIndex += 1
        }
        consumed += Int64(count)
        previous = samples[count - 1]
        var data = Data(capacity: output.count * 2)
        for sample in output {
            withUnsafeBytes(of: sample.littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }
}

/// A Fast Voice transcription session that can hand on the audio heard after its request ended, so the
/// start of the next request is not lost while the next session connects.
@MainActor
protocol FastVoiceTrailingAudio: AnyObject {
    func takeNextUtterancePCM() -> Data?
}

/// Errors of the OpenAI and Gemini transcription sessions, in words for the owner.
enum CloudTranscriptionError: LocalizedError, Equatable {
    case unauthorized(provider: String)
    case notStarted(provider: String)
    case rejected(provider: String, message: String)
    /// The service is closing a connection that ran its time (Gemini about every ten minutes, OpenAI
    /// after an hour). Nothing is wrong: Fast Voice connects again at once and counts no failure.
    case expired(provider: String)

    var errorDescription: String? {
        switch self {
        case .unauthorized(let provider):
            AppLocalization.text(LocalizedStringResource("\(provider) did not accept the key. Check the \(provider) key in Settings › Models."))
        case .notStarted(let provider):
            AppLocalization.text(LocalizedStringResource("\(provider) transcription did not start. Check the connection and try again."))
        case .rejected(let provider, let message):
            AppLocalization.text(LocalizedStringResource("\(provider) transcription stopped: \(message)"))
        case .expired(let provider):
            AppLocalization.text(LocalizedStringResource("\(provider) ended the connection. Connecting again."))
        }
    }

    var isExpired: Bool {
        if case .expired = self { return true }
        return false
    }

    var statusCode: Int? {
        if case .unauthorized = self { return 401 }
        return nil
    }
}

/// OpenAI's live transcription for Fast Voice (`gpt-live-transcribe`, with the OpenAI key from Models).
///
/// The model writes the words as they are spoken but cannot tell when the owner has finished, so the
/// session does, as StrictOnDeviceSpeechSession does: a pause after the words (`silenceDebounce` without
/// speech), or words that stop changing (`partialStabilityTimeout`, over music) end the request. It is
/// then committed and its final transcript is the request. A request OpenAI finds no words in (noise)
/// is dropped and the session keeps listening, without an error.
@MainActor
final class OpenAIRealtimeTranscriptionSession: FastVoiceTranscriptionSession, FastVoiceTrailingAudio {
    static let endpoint = URL(string: "wss://api.openai.com/v1/realtime?intent=transcription")!
    static let model = "gpt-live-transcribe"
    static let outputSampleRate = 24_000
    static let defaultReadyTimeout: Duration = .seconds(10)
    static let defaultSilenceDebounce: Duration = .milliseconds(800)
    static let defaultPartialStabilityTimeout: Duration = .milliseconds(1_800)
    static let defaultFinalResultTimeout: Duration = .seconds(4)
    /// Audio kept while connecting: 5 s at 16 kHz.
    static let maxPreStartBufferedBytes = 16_000 * 2 * 5
    /// Audio kept for the next request after this one ended: 3 s at 16 kHz.
    static let maxTrailingBytes = 16_000 * 2 * 3
    /// Audio without a word is dropped from OpenAI's buffer after this long (quiet), or `maxIdleAudio`
    /// (over music), so a long wait between requests never grows it without end.
    static let quietIdleAudio: Duration = .seconds(15)
    static let maxIdleAudio: Duration = .seconds(60)

    /// Names the owner says that a general model would mishear.
    static let keywords: [String] = [
        "Ishoki", "YouTube", "Instagram", "WhatsApp", "Messenger", "Facebook", "TikTok", "Spotify", "Snapchat",
        "Gmail", "Google Maps", "Safari", "ChatGPT", "Netflix", "Uber", "Telegram", "Calculator", "Settings",
        "CommBank", "Woolworths", "Coles", "Reddit", "Discord", "LinkedIn",
    ] + FastVoiceTranscriber.defaultContextTerms.filter { $0 != "Ishoki" }

    static let prompt = "Short spoken requests to Ishoki, an iPhone assistant: open apps, tap, type, search, scroll, go back. The speaker may be in a car or near music."

    let providerKey: FastVoiceTranscriptionProviderKey = .openai

    private let apiKey: String
    private let requestConfig: FastVoiceTranscriptionRequest
    private let nearField: Bool
    private let transportFactory: @MainActor () -> FastVoiceWebSocketTransport
    private let readyTimeout: Duration
    private let silenceDebounce: Duration
    private let partialStabilityTimeout: Duration
    private let finalResultTimeout: Duration
    private let sleep: @Sendable (Duration) async throws -> Void
    private let now: @Sendable () -> ContinuousClock.Instant

    private var transport: FastVoiceWebSocketTransport?
    private var onPartial: (@MainActor (String) -> Void)?
    private var onFinal: (@MainActor (String) -> Void)?
    private var onError: (@MainActor (Error) -> Void)?

    private var started = false
    private var ready = false
    private var triedPlainSetup = false
    private var emittedFinal = false
    private var terminated = false
    private var cancelled = false
    private var finishRequested = false

    private var resampler: PCM16Resampler
    private var preStartBuffer: [Data] = []
    private var preStartBufferedBytes = 0
    private var trailingPCM = Data()
    private var outbound: AsyncStream<String>.Continuation?
    private var writerTask: Task<Void, Never>?
    private var readerTask: Task<Void, Never>?
    private var readyTimeoutTask: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?
    private var finalTimeoutTask: Task<Void, Never>?

    /// Words by item, as OpenAI sends them; the latest item is the request being spoken.
    private var itemTexts: [String: String] = [:]
    private var liveItemID: String?
    private var latestPartial = ""
    private var partialStableSince: ContinuousClock.Instant?
    /// Set from the commit until its final transcript (or nothing) arrives.
    private var committing = false
    private var committedItemID: String?
    /// Audio sent since the last word or the last commit, in 16 kHz bytes.
    private var idleAudioBytes = 0

    init(
        apiKey: String,
        request: FastVoiceTranscriptionRequest = FastVoiceTranscriptionRequest(),
        nearField: Bool = false,
        transportFactory: @escaping @MainActor () -> FastVoiceWebSocketTransport = { SystemFastVoiceWebSocketTransport() },
        readyTimeout: Duration = OpenAIRealtimeTranscriptionSession.defaultReadyTimeout,
        silenceDebounce: Duration = OpenAIRealtimeTranscriptionSession.defaultSilenceDebounce,
        partialStabilityTimeout: Duration = OpenAIRealtimeTranscriptionSession.defaultPartialStabilityTimeout,
        finalResultTimeout: Duration = OpenAIRealtimeTranscriptionSession.defaultFinalResultTimeout,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.requestConfig = request
        self.nearField = nearField
        self.transportFactory = transportFactory
        self.readyTimeout = readyTimeout
        self.silenceDebounce = silenceDebounce
        self.partialStabilityTimeout = partialStabilityTimeout
        self.finalResultTimeout = finalResultTimeout
        self.sleep = sleep
        self.now = now
        self.resampler = PCM16Resampler(from: Int(request.sampleRate), to: Self.outputSampleRate)
    }

    // MARK: - Protocol

    /// The languages OpenAI listens for: only English for an English iPhone (noise once came through as
    /// Korean and Chinese), else the app's hints.
    static func languages(for hints: [String]) -> [String] {
        let codes = hints.map { String($0.lowercased().prefix(2)) }.filter { $0.count == 2 }
        var seen = Set<String>()
        let unique = codes.filter { seen.insert($0).inserted }
        guard let primary = unique.first else { return ["en"] }
        return primary == "en" ? ["en"] : Array(unique.prefix(3))
    }

    /// OpenAI's word that the connection has run its time.
    static func isSessionExpiry(code: String, message: String) -> Bool {
        let lower = message.lowercased()
        return code == "session_expired" || lower.contains("maximum duration") || lower.contains("session expired")
    }

    static func sessionUpdateJSON(languages: [String], nearField: Bool, plain: Bool) throws -> String {
        var transcription: [String: Any] = ["model": model]
        var input: [String: Any] = [
            "format": ["type": "audio/pcm", "rate": outputSampleRate],
            "turn_detection": NSNull(),
        ]
        if !plain {
            transcription["languages"] = languages
            transcription["keywords"] = keywords
            transcription["prompt"] = prompt
            input["noise_reduction"] = ["type": nearField ? "near_field" : "far_field"]
        }
        input["transcription"] = transcription
        let event: [String: Any] = [
            "type": "session.update",
            "session": ["type": "transcription", "audio": ["input": input]],
        ]
        let data = try JSONSerialization.data(withJSONObject: event, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    func start(
        onPartial: @escaping @MainActor (String) -> Void,
        onFinal: @escaping @MainActor (String) -> Void,
        onError: @escaping @MainActor (Error) -> Void
    ) async throws {
        guard !started, !cancelled, !terminated else { return }
        started = true
        guard !apiKey.isEmpty else { throw FastVoiceTranscriptionRegistryError.missingCredentials(.openai) }
        self.onPartial = onPartial
        self.onFinal = onFinal
        self.onError = onError

        var request = URLRequest(url: Self.endpoint, timeoutInterval: 15)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let transport = transportFactory()
        self.transport = transport
        let update = try Self.sessionUpdateJSON(
            languages: Self.languages(for: requestConfig.languageHints), nearField: nearField, plain: false
        )
        do {
            try await transport.connect(request: request)
            guard !cancelled, !terminated else { return teardownWithoutCallbacks() }
            try await transport.sendText(update)
            guard !cancelled, !terminated else { return teardownWithoutCallbacks() }
        } catch {
            let mapped = mapTransportError(error, transport: transport)
            terminated = true
            teardownWithoutCallbacks()
            throw mapped
        }
        AppLog.shared.add("voice", "fast transcription provider=openai state=config_sent nearField=\(nearField)")
        startWriter(transport: transport)
        armReadyTimeout()
        startReader(transport: transport)
    }

    func append(_ pcm16LE: Data) {
        guard !cancelled, !terminated, !pcm16LE.isEmpty else { return }
        if emittedFinal { return }
        if committing {
            // Words after the request ended belong to the next one: keep them for the next session
            // instead of sending them after the commit.
            trailingPCM.append(pcm16LE)
            if trailingPCM.count > Self.maxTrailingBytes { trailingPCM.removeFirst(trailingPCM.count - Self.maxTrailingBytes) }
            return
        }
        guard ready else {
            preStartBuffer.append(pcm16LE)
            preStartBufferedBytes += pcm16LE.count
            while preStartBufferedBytes > Self.maxPreStartBufferedBytes, !preStartBuffer.isEmpty {
                preStartBufferedBytes -= preStartBuffer.removeFirst().count
            }
            return
        }
        send(pcm16LE)
        let speech = PCM16SpeechActivity.containsSpeech(pcm16LE)
        if !latestPartial.isEmpty, !committing, !finishRequested, speech { armSilenceDebounce() }
        dropIdleAudioIfLong(afterAppending: pcm16LE.count, speech: speech)
    }

    func finish() {
        guard !cancelled, !terminated, !emittedFinal, !finishRequested else { return }
        finishRequested = true
        debounceTask?.cancel()
        debounceTask = nil
        if ready { commit() }
    }

    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        terminated = true
        teardownWithoutCallbacks()
    }

    func takeNextUtterancePCM() -> Data? {
        guard emittedFinal, !cancelled, !trailingPCM.isEmpty else { return nil }
        defer { trailingPCM = Data() }
        return trailingPCM
    }

    // MARK: - Connection

    private func startWriter(transport: FastVoiceWebSocketTransport) {
        let (stream, continuation) = AsyncStream<String>.makeStream()
        outbound = continuation
        writerTask = Task { @MainActor [weak self, transport] in
            for await text in stream {
                guard let self, !self.cancelled, !self.terminated else { break }
                do {
                    try await transport.sendText(text)
                } catch {
                    guard !self.cancelled, !self.terminated else { break }
                    self.fail(with: self.mapTransportError(error, transport: transport))
                    break
                }
            }
        }
    }

    private func startReader(transport: FastVoiceWebSocketTransport) {
        readerTask = Task { @MainActor [weak self, transport] in
            while let self, !self.cancelled, !self.terminated {
                do {
                    let message = try await transport.receive()
                    guard !self.cancelled, !self.terminated else { break }
                    switch message {
                    case .string(let text): self.handle(text)
                    case .data(let data): self.handle(String(decoding: data, as: UTF8.self))
                    }
                } catch {
                    guard !self.cancelled, !self.terminated else { break }
                    self.fail(with: self.mapTransportError(error, transport: transport))
                    break
                }
            }
        }
    }

    private func armReadyTimeout() {
        readyTimeoutTask?.cancel()
        readyTimeoutTask = Task { @MainActor [weak self, sleep, readyTimeout] in
            do { try await sleep(readyTimeout) } catch { return }
            guard let self, !Task.isCancelled, !self.ready, !self.cancelled, !self.terminated else { return }
            self.fail(with: CloudTranscriptionError.notStarted(provider: "OpenAI"))
        }
    }

    private func send(_ pcm16k: Data) {
        let pcm = resampler.process(pcm16k)
        guard !pcm.isEmpty else { return }
        enqueue(["type": "input_audio_buffer.append", "audio": pcm.base64EncodedString()])
    }

    private func enqueue(_ event: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: event) else { return }
        outbound?.yield(String(decoding: data, as: UTF8.self))
    }

    // MARK: - Server events

    private func handle(_ text: String) {
        guard let data = text.data(using: .utf8),
              let event = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = event["type"] as? String else { return }
        switch type {
        case "session.updated":
            becomeReady()
        case "error":
            handleErrorEvent(event["error"] as? [String: Any] ?? [:])
        case "input_audio_buffer.committed":
            committedItemID = event["item_id"] as? String
        case "conversation.item.input_audio_transcription.delta":
            guard let itemID = event["item_id"] as? String, let delta = event["delta"] as? String else { return }
            handleDelta(delta, itemID: itemID)
        case "conversation.item.input_audio_transcription.completed":
            guard let itemID = event["item_id"] as? String else { return }
            handleCompleted(event["transcript"] as? String ?? "", itemID: itemID)
        case "conversation.item.input_audio_transcription.failed":
            guard let itemID = event["item_id"] as? String, itemID == committedItemID || committedItemID == nil, committing else { return }
            let code = (event["error"] as? [String: Any])?["code"] as? String ?? "unknown"
            AppLog.shared.add("voice", "fast transcription provider=openai state=no_words code=\(code)")
            listenAgain()
        default:
            break
        }
    }

    private func becomeReady() {
        guard !ready else { return }
        ready = true
        readyTimeoutTask?.cancel()
        readyTimeoutTask = nil
        AppLog.shared.add("voice", "fast transcription provider=openai state=ready plain=\(triedPlainSetup)")
        let buffered = preStartBuffer
        preStartBuffer.removeAll()
        preStartBufferedBytes = 0
        for chunk in buffered { send(chunk) }
        if finishRequested { commit() }
    }

    private func handleErrorEvent(_ error: [String: Any]) {
        let code = error["code"] as? String ?? "unknown"
        let message = VoiceDirect.scrubSecrets(error["message"] as? String ?? code)
        AppLog.shared.add("voice", "fast transcription provider=openai state=error code=\(code) ready=\(ready)")
        if !ready {
            if code == "invalid_api_key" || message.lowercased().contains("api key") {
                return fail(with: CloudTranscriptionError.unauthorized(provider: "OpenAI"))
            }
            // A setting this model does not take: once more with only the model, the format and no VAD.
            if !triedPlainSetup, let plain = try? Self.sessionUpdateJSON(languages: [], nearField: nearField, plain: true) {
                triedPlainSetup = true
                outbound?.yield(plain)
                return
            }
            return fail(with: CloudTranscriptionError.rejected(provider: "OpenAI", message: message))
        }
        if Self.isSessionExpiry(code: code, message: message) {
            // The connection ran its time (an hour). The words heard so far are the request; otherwise
            // Fast Voice connects again at once without counting a failure.
            if !latestPartial.isEmpty { return emitFinalOnce(latestPartial) }
            return fail(with: CloudTranscriptionError.expired(provider: "OpenAI"))
        }
        // Most errors leave the session open. A commit with no audio, or anything wrong with the request
        // being committed, only means nothing was heard.
        if committing { listenAgain() }
    }

    private func handleDelta(_ delta: String, itemID: String) {
        guard !emittedFinal else { return }
        itemTexts[itemID, default: ""] += delta
        if itemID != committedItemID || !committing { liveItemID = itemID }
        idleAudioBytes = 0
        guard itemID == liveItemID, !committing else { return }
        let text = (itemTexts[itemID] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text != latestPartial else { return }
        latestPartial = text
        partialStableSince = now()
        onPartial?(text)
        if !finishRequested { armSilenceDebounce() }
    }

    private func handleCompleted(_ transcript: String, itemID: String) {
        guard committing, committedItemID == nil || itemID == committedItemID else { return }
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            AppLog.shared.add("voice", "fast transcription provider=openai state=no_words code=empty")
            return listenAgain()
        }
        emitFinalOnce(text)
    }

    // MARK: - End of a request

    private func armSilenceDebounce() {
        let wait: Duration
        if let since = partialStableSince {
            let remaining = partialStabilityTimeout - since.duration(to: now())
            if remaining <= .zero { return commit() }
            wait = min(silenceDebounce, remaining)
        } else {
            partialStableSince = now()
            wait = min(silenceDebounce, partialStabilityTimeout)
        }
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self, sleep, wait] in
            do { try await sleep(wait) } catch { return }
            guard let self, !Task.isCancelled, !self.cancelled, !self.terminated, !self.emittedFinal,
                  !self.committing, !self.latestPartial.isEmpty else { return }
            self.commit()
        }
    }

    private func commit() {
        guard ready, !committing, !cancelled, !terminated, !emittedFinal else { return }
        debounceTask?.cancel()
        debounceTask = nil
        committing = true
        committedItemID = nil
        trailingPCM = Data()
        enqueue(["type": "input_audio_buffer.commit"])
        finalTimeoutTask?.cancel()
        finalTimeoutTask = Task { @MainActor [weak self, sleep, finalResultTimeout] in
            do { try await sleep(finalResultTimeout) } catch { return }
            guard let self, !Task.isCancelled, self.committing, !self.cancelled, !self.terminated, !self.emittedFinal else { return }
            // No final in time: the words already heard are the request, rather than an error.
            let heard = self.latestPartial
            AppLog.shared.add("voice", "fast transcription provider=openai state=final_timeout used_partial=\(!heard.isEmpty)")
            if heard.isEmpty { self.listenAgain() } else { self.emitFinalOnce(heard) }
        }
    }

    /// Nothing came of the last commit: listen for the next request on the same connection.
    private func listenAgain() {
        finalTimeoutTask?.cancel()
        finalTimeoutTask = nil
        committing = false
        committedItemID = nil
        liveItemID = nil
        itemTexts.removeAll()
        latestPartial = ""
        partialStableSince = nil
        trailingPCM = Data()
        idleAudioBytes = 0
        if finishRequested {
            // Asked to finish and nothing was said: end quietly.
            terminated = true
            teardownWithoutCallbacks()
        }
    }

    private func dropIdleAudioIfLong(afterAppending bytes: Int, speech: Bool) {
        guard latestPartial.isEmpty, !committing else { return }
        idleAudioBytes += bytes
        let bytesPerSecond = Int(requestConfig.sampleRate) * 2
        let quiet = idleAudioBytes >= bytesPerSecond * Int(Self.quietIdleAudio.components.seconds) && !speech
        let long = idleAudioBytes >= bytesPerSecond * Int(Self.maxIdleAudio.components.seconds)
        guard quiet || long else { return }
        idleAudioBytes = 0
        itemTexts.removeAll()
        liveItemID = nil
        enqueue(["type": "input_audio_buffer.clear"])
    }

    private func emitFinalOnce(_ text: String) {
        guard !cancelled, !terminated, !emittedFinal else { return }
        emittedFinal = true
        terminated = true
        let callback = onFinal
        let trailing = trailingPCM
        teardownWithoutCallbacks()
        trailingPCM = trailing
        callback?(text)
    }

    private func fail(with error: Error) {
        guard !cancelled, !terminated, !emittedFinal else { return }
        terminated = true
        let callback = onError
        teardownWithoutCallbacks()
        callback?(error)
    }

    private func mapTransportError(_ error: Error, transport: FastVoiceWebSocketTransport) -> Error {
        if error is CloudTranscriptionError { return error }
        if let code = transport.failureCode, code == 401 || code == 403 {
            return CloudTranscriptionError.unauthorized(provider: "OpenAI")
        }
        let message = VoiceDirect.scrubSecrets(error.localizedDescription.replacingOccurrences(of: apiKey, with: "the API key"))
        return FastVoiceTranscriberError.upstream(code: transport.failureCode ?? (error as NSError).code, message: message)
    }

    private func teardownWithoutCallbacks() {
        ready = false
        onPartial = nil
        onFinal = nil
        onError = nil
        preStartBuffer.removeAll()
        preStartBufferedBytes = 0
        outbound?.finish()
        outbound = nil
        writerTask?.cancel()
        writerTask = nil
        readerTask?.cancel()
        readerTask = nil
        readyTimeoutTask?.cancel()
        readyTimeoutTask = nil
        debounceTask?.cancel()
        debounceTask = nil
        finalTimeoutTask?.cancel()
        finalTimeoutTask = nil
        trailingPCM = Data()
        transport?.close()
        transport = nil
    }
}
