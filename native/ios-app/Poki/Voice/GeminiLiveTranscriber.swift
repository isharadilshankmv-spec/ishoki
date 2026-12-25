import Foundation

/// Gemini Live as Fast Voice's transcription (with the Gemini key from Models): Gemini hears when the
/// owner starts and stops speaking (its voice activity detection, set to need clear speech so noise and
/// music count less), writes what was said, and is told never to answer. The end of speech, Gemini's
/// own answer starting, or words that stop changing end the request; a short grace collects the last
/// words. A request with no words in it is dropped quietly and the session keeps listening.
@MainActor
final class GeminiLiveTranscriptionSession: FastVoiceTranscriptionSession, FastVoiceTrailingAudio {
    static let defaultSetupTimeout: Duration = .seconds(10)
    static let defaultFinalGrace: Duration = .milliseconds(450)
    static let defaultPartialStabilityTimeout: Duration = .milliseconds(2_200)
    static let maxPreStartBufferedBytes = 16_000 * 2 * 5
    static let maxTrailingBytes = 16_000 * 2 * 3

    static let instructions = """
        You only listen. Never answer, never speak and never call a tool: stay silent whatever is said. \
        The speaker gives short requests to Ishoki, an iPhone assistant.
        """

    /// Names for Gemini's transcription to listen for.
    static let vocabulary: [String] = Array(OpenAIRealtimeTranscriptionSession.keywords.prefix(30))

    let providerKey: FastVoiceTranscriptionProviderKey = .gemini

    private let apiKey: String
    private let requestConfig: FastVoiceTranscriptionRequest
    private let models: [String]
    private let transportFactory: @MainActor () -> FastVoiceWebSocketTransport
    private let setupTimeout: Duration
    private let finalGrace: Duration
    private let partialStabilityTimeout: Duration
    private let sleep: @Sendable (Duration) async throws -> Void
    private let now: @Sendable () -> ContinuousClock.Instant

    private var transport: FastVoiceWebSocketTransport?
    private var onPartial: (@MainActor (String) -> Void)?
    private var onFinal: (@MainActor (String) -> Void)?
    private var onError: (@MainActor (Error) -> Void)?

    private var started = false
    private var ready = false
    private var emittedFinal = false
    private var terminated = false
    private var cancelled = false
    private var finishRequested = false

    private var preStartBuffer: [Data] = []
    private var preStartBufferedBytes = 0
    private var trailingPCM = Data()
    private var outbound: AsyncStream<String>.Continuation?
    private var writerTask: Task<Void, Never>?
    private var readerTask: Task<Void, Never>?
    private var graceTask: Task<Void, Never>?
    private var stabilityTask: Task<Void, Never>?

    /// Gemini's final words for this request, in pieces as they come.
    private var heard = ""
    /// Its quick guess while the owner is still speaking.
    private var interim = ""
    private var latestPartial = ""
    private var ending = false

    init(
        apiKey: String,
        request: FastVoiceTranscriptionRequest = FastVoiceTranscriptionRequest(),
        models: [String] = [GeminiVoiceAdapter.defaultModel, GeminiVoiceAdapter.fallbackModel],
        transportFactory: @escaping @MainActor () -> FastVoiceWebSocketTransport = { SystemFastVoiceWebSocketTransport() },
        setupTimeout: Duration = GeminiLiveTranscriptionSession.defaultSetupTimeout,
        finalGrace: Duration = GeminiLiveTranscriptionSession.defaultFinalGrace,
        partialStabilityTimeout: Duration = GeminiLiveTranscriptionSession.defaultPartialStabilityTimeout,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.requestConfig = request
        self.models = models.isEmpty ? [GeminiVoiceAdapter.defaultModel] : models
        self.transportFactory = transportFactory
        self.setupTimeout = setupTimeout
        self.finalGrace = finalGrace
        self.partialStabilityTimeout = partialStabilityTimeout
        self.sleep = sleep
        self.now = now
    }

    /// BCP-47 codes for Gemini's transcription, the same languages as OpenAI's; only the primary
    /// language carries the phone's region ("en-AU").
    static func languageCodes(for hints: [String], locale: Locale) -> [String] {
        let languages = OpenAIRealtimeTranscriptionSession.languages(for: hints)
        let region = locale.region?.identifier
        return languages.enumerated().map { index, code in
            switch code {
            case "en": index == 0 ? (region.map { "en-\($0)" } ?? "en-US") : "en-US"
            case "zh": "zh-CN"
            default: code
            }
        }
    }

    static func setupJSON(model: String, languageCodes: [String], plain: Bool) throws -> String {
        let modelPath = model.hasPrefix("models/") ? model : "models/\(model)"
        var transcription: [String: Any] = [:]
        var setup: [String: Any] = [
            "model": modelPath,
            "generationConfig": ["responseModalities": ["AUDIO"]],
            "systemInstruction": ["parts": [["text": instructions]]],
        ]
        var detection: [String: Any] = [
            "disabled": false,
            "startOfSpeechSensitivity": "START_SENSITIVITY_LOW",
            "endOfSpeechSensitivity": "END_SENSITIVITY_LOW",
            "prefixPaddingMs": 300,
            "silenceDurationMs": 700,
        ]
        if plain {
            detection["silenceDurationMs"] = 500
        } else {
            if !languageCodes.isEmpty { transcription["languageCodes"] = languageCodes }
            transcription["customVocabulary"] = vocabulary
            setup["proactivity"] = ["proactiveAudio": true]
        }
        setup["inputAudioTranscription"] = transcription
        setup["realtimeInputConfig"] = ["automaticActivityDetection": detection]
        let data = try JSONSerialization.data(withJSONObject: ["setup": setup], options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    func start(
        onPartial: @escaping @MainActor (String) -> Void,
        onFinal: @escaping @MainActor (String) -> Void,
        onError: @escaping @MainActor (Error) -> Void
    ) async throws {
        guard !started, !cancelled, !terminated else { return }
        started = true
        guard !apiKey.isEmpty else { throw FastVoiceTranscriptionRegistryError.missingCredentials(.gemini) }
        self.onPartial = onPartial
        self.onFinal = onFinal
        self.onError = onError

        // The full setup first; if Gemini turns it down, the plain one Standard Voice uses, then the
        // other live model.
        let codes = Self.languageCodes(for: requestConfig.languageHints, locale: requestConfig.locale)
        var attempts: [(model: String, plain: Bool)] = [(models[0], false), (models[0], true)]
        for model in models.dropFirst() { attempts.append((model, true)) }
        var lastError: Error = CloudTranscriptionError.notStarted(provider: "Gemini")
        for attempt in attempts {
            guard !cancelled, !terminated else { return teardownWithoutCallbacks() }
            do {
                let transport = try await connect(model: attempt.model, languageCodes: codes, plain: attempt.plain)
                guard !cancelled, !terminated else {
                    transport.close()
                    return teardownWithoutCallbacks()
                }
                self.transport = transport
                AppLog.shared.add("voice", "fast transcription provider=gemini state=ready plain=\(attempt.plain)")
                becomeReady(transport: transport)
                return
            } catch let error as CloudTranscriptionError where error.statusCode == 401 {
                lastError = error
                break
            } catch {
                lastError = error
                AppLog.shared.add("voice", "fast transcription provider=gemini state=setup_failed plain=\(attempt.plain) code=\((error as NSError).code)")
            }
        }
        terminated = true
        teardownWithoutCallbacks()
        throw lastError
    }

    /// One connection, through Gemini's setup reply.
    private func connect(model: String, languageCodes: [String], plain: Bool) async throws -> FastVoiceWebSocketTransport {
        guard let url = URL(string: GeminiVoiceAdapter.endpoint) else { throw GeminiVoiceFailure.invalidEndpoint }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        let transport = transportFactory()
        let setup = try Self.setupJSON(model: model, languageCodes: languageCodes, plain: plain)
        let timeout = Task { @MainActor [sleep, setupTimeout] in
            do { try await sleep(setupTimeout) } catch { return }
            guard !Task.isCancelled else { return }
            transport.close()
        }
        defer { timeout.cancel() }
        do {
            try await transport.connect(request: request)
            try await transport.sendText(setup)
            while true {
                let message: FastVoiceWebSocketMessage = try await transport.receive()
                let text: String
                switch message {
                case .string(let value): text = value
                case .data(let data): text = String(decoding: data, as: UTF8.self)
                }
                guard let json = Self.object(text) else { continue }
                if json["setupComplete"] != nil { return transport }
                if let error = json["error"] as? [String: Any] {
                    let code = error["code"] as? Int ?? 0
                    transport.close()
                    if code == 401 || code == 403 { throw CloudTranscriptionError.unauthorized(provider: "Gemini") }
                    let reason = GeminiVoiceFailure.redact(error["message"] as? String ?? "setup rejected", secret: apiKey)
                    throw CloudTranscriptionError.rejected(provider: "Gemini", message: reason)
                }
            }
        } catch let error as CloudTranscriptionError {
            throw error
        } catch {
            let code = transport.failureCode
            transport.close()
            if code == 401 || code == 403 { throw CloudTranscriptionError.unauthorized(provider: "Gemini") }
            let message = GeminiVoiceFailure.redact(error.localizedDescription, secret: apiKey)
            throw FastVoiceTranscriberError.upstream(code: code ?? (error as NSError).code, message: message)
        }
    }

    func append(_ pcm16LE: Data) {
        guard !cancelled, !terminated, !emittedFinal, !pcm16LE.isEmpty else { return }
        if ending {
            trailingPCM.append(pcm16LE)
            if trailingPCM.count > Self.maxTrailingBytes { trailingPCM.removeFirst(trailingPCM.count - Self.maxTrailingBytes) }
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
    }

    func finish() {
        guard !cancelled, !terminated, !emittedFinal, !finishRequested else { return }
        finishRequested = true
        if ready { endRequest(reason: "finish") }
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

    // MARK: - Streaming

    private func becomeReady(transport: FastVoiceWebSocketTransport) {
        ready = true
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
                    // A connection that ends after the words came is the end of the request.
                    if !self.currentWords.isEmpty { return self.emitFinalOnce(self.currentWords) }
                    self.fail(with: self.mapTransportError(error, transport: transport))
                    break
                }
            }
        }
        let buffered = preStartBuffer
        preStartBuffer.removeAll()
        preStartBufferedBytes = 0
        for chunk in buffered { send(chunk) }
        if finishRequested { endRequest(reason: "finish") }
    }

    private func send(_ pcm16LE: Data) {
        let event: [String: Any] = [
            "realtimeInput": ["audio": ["data": pcm16LE.base64EncodedString(), "mimeType": "audio/pcm;rate=16000"]],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: event) else { return }
        outbound?.yield(String(decoding: data, as: UTF8.self))
    }

    private static func object(_ text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private var currentWords: String {
        let final = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        return final.isEmpty ? interim.trimmingCharacters(in: .whitespacesAndNewlines) : final
    }

    private func handle(_ text: String) {
        guard let message = Self.object(text) else { return }
        if message["goAway"] != nil {
            // Gemini closes every connection after a while (about ten minutes) and says so first. Words
            // already heard are the request; otherwise Fast Voice connects again at once, which is not a
            // failure (CloudTranscriptionError.expired), so a long quiet drive never ends on the iPhone's
            // own recognizer.
            AppLog.shared.add("voice", "fast transcription provider=gemini state=go_away words=\(!currentWords.isEmpty)")
            if !currentWords.isEmpty { return endRequest(reason: "go_away") }
            return fail(with: CloudTranscriptionError.expired(provider: "Gemini"))
        }
        if let activity = message["voiceActivity"] as? [String: Any], let type = activity["type"] as? String {
            if type == "ACTIVITY_START", ending, currentWords.isEmpty {
                // Speech again before anything was written: still the same request.
                ending = false
                graceTask?.cancel()
            } else if type == "ACTIVITY_END" {
                endRequest(reason: "activity_end")
            }
        }
        if let content = message["serverContent"] as? [String: Any] {
            if let interimText = (content["interimInputTranscription"] as? [String: Any])?["text"] as? String {
                interim = interimText
                updatePartial()
            }
            if let chunk = (content["inputTranscription"] as? [String: Any])?["text"] as? String, !chunk.isEmpty {
                heard += chunk
                updatePartial()
                if ending { armGrace() }
            }
            // Gemini starting its answer, or ending its turn, means the owner's turn is over.
            if content["modelTurn"] != nil || content["turnComplete"] as? Bool == true
                || content["generationComplete"] as? Bool == true {
                endRequest(reason: "model_turn")
            }
        }
        if let error = message["error"] as? [String: Any] {
            let reason = GeminiVoiceFailure.redact(error["message"] as? String ?? "error", secret: apiKey)
            AppLog.shared.add("voice", "fast transcription provider=gemini state=error code=\(error["code"] as? Int ?? 0)")
            if !currentWords.isEmpty { return emitFinalOnce(currentWords) }
            fail(with: CloudTranscriptionError.rejected(provider: "Gemini", message: reason))
        }
    }

    private func updatePartial() {
        let words = currentWords.count >= interim.trimmingCharacters(in: .whitespacesAndNewlines).count
            ? currentWords : interim.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, words != latestPartial, !ending else { return }
        latestPartial = words
        onPartial?(words)
        armStability()
    }

    /// Words that stop changing for a while end the request even if Gemini still hears sound (music).
    private func armStability() {
        stabilityTask?.cancel()
        stabilityTask = Task { @MainActor [weak self, sleep, partialStabilityTimeout] in
            do { try await sleep(partialStabilityTimeout) } catch { return }
            guard let self, !Task.isCancelled, !self.ending, !self.emittedFinal, !self.terminated else { return }
            self.endRequest(reason: "stable")
        }
    }

    private func endRequest(reason: String) {
        guard ready, !emittedFinal, !terminated, !cancelled else { return }
        if !ending {
            ending = true
            trailingPCM = Data()
            stabilityTask?.cancel()
            AppLog.shared.add("voice", "fast transcription provider=gemini state=ending reason=\(reason)")
        }
        armGrace()
    }

    /// The last words can come just after the end of speech: wait a moment for them.
    private func armGrace() {
        graceTask?.cancel()
        graceTask = Task { @MainActor [weak self, sleep, finalGrace] in
            do { try await sleep(finalGrace) } catch { return }
            guard let self, !Task.isCancelled, self.ending, !self.emittedFinal, !self.terminated else { return }
            let words = self.currentWords
            if words.isEmpty {
                self.listenAgain()
            } else {
                self.emitFinalOnce(words)
            }
        }
    }

    private func listenAgain() {
        ending = false
        heard = ""
        interim = ""
        latestPartial = ""
        trailingPCM = Data()
        if finishRequested {
            terminated = true
            teardownWithoutCallbacks()
        }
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
        if let code = transport.failureCode, code == 401 || code == 403 {
            return CloudTranscriptionError.unauthorized(provider: "Gemini")
        }
        let message = GeminiVoiceFailure.redact(error.localizedDescription, secret: apiKey)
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
        graceTask?.cancel()
        graceTask = nil
        stabilityTask?.cancel()
        stabilityTask = nil
        trailingPCM = Data()
        transport?.close()
        transport = nil
    }
}
