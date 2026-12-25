import AVFoundation
import Foundation
import XCTest
@testable import Poki

/// A fake WebSocket for the OpenAI and Gemini transcription sessions: collects what the session
/// sends and lets the test push server events.
@MainActor
private final class CloudTestTransport: FastVoiceWebSocketTransport {
    var failureCode: Int?
    var connectedRequest: URLRequest?
    var sentTexts: [String] = []
    var closed = false

    private let stream: AsyncThrowingStream<FastVoiceWebSocketMessage, Error>
    private let continuation: AsyncThrowingStream<FastVoiceWebSocketMessage, Error>.Continuation
    private var iterator: AsyncThrowingStream<FastVoiceWebSocketMessage, Error>.AsyncIterator?
    private var isReceiving = false

    init() {
        var cont: AsyncThrowingStream<FastVoiceWebSocketMessage, Error>.Continuation!
        stream = AsyncThrowingStream { cont = $0 }
        continuation = cont
    }

    func connect(request: URLRequest) async throws { connectedRequest = request }
    func sendText(_ text: String) async throws { sentTexts.append(text) }
    func sendData(_ data: Data) async throws {}

    func receive() async throws -> FastVoiceWebSocketMessage {
        precondition(!isReceiving, "Concurrent receive() calls are not supported")
        isReceiving = true
        var local = iterator ?? stream.makeAsyncIterator()
        iterator = nil
        defer {
            iterator = local
            isReceiving = false
        }
        guard let next = try await local.next() else { throw URLError(.cancelled) }
        return next
    }

    func push(_ text: String) { continuation.yield(.string(text)) }

    func close() {
        closed = true
        continuation.finish()
    }
}

/// A transcription session that does nothing, for counting when a cloud factory is built.
@MainActor
private final class CloudTestSession: FastVoiceTranscriptionSession {
    let providerKey: FastVoiceTranscriptionProviderKey
    init(providerKey: FastVoiceTranscriptionProviderKey) { self.providerKey = providerKey }

    func start(
        onPartial: @escaping @MainActor (String) -> Void,
        onFinal: @escaping @MainActor (String) -> Void,
        onError: @escaping @MainActor (Error) -> Void
    ) async throws {}
    func append(_ pcm16LE: Data) {}
    func finish() {}
    func cancel() {}
}

/// OpenAI and Gemini as Fast Voice's transcription (the owner, Dec 25 2026: "enable Gemini and OpenAI
/// for those like fast transcribing as well"), using the keys saved in Models, and the on-device
/// fallback that never sends audio to another cloud vendor.
@MainActor
final class FastVoiceCloudTranscriptionTests: XCTestCase {
    // MARK: - Helpers

    private func waitUntil(
        _ what: String,
        timeout: Duration = .seconds(3),
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline {
                XCTFail("Timed out waiting for \(what)", file: file, line: line)
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func object(_ text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private func events(_ transport: CloudTestTransport, type: String) -> [[String: Any]] {
        transport.sentTexts.compactMap { object($0) }.filter { $0["type"] as? String == type }
    }

    private func appendedAudio(_ transport: CloudTestTransport) -> Data {
        var audio = Data()
        for event in events(transport, type: "input_audio_buffer.append") {
            if let base64 = event["audio"] as? String, let data = Data(base64Encoded: base64) { audio.append(data) }
        }
        return audio
    }

    private func constantPCM(samples: Int, value: Int16) -> Data {
        var data = Data(capacity: samples * 2)
        for _ in 0..<samples {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }

    private func samples(_ data: Data) -> [Int16] {
        let count = data.count / 2
        return data.withUnsafeBytes { raw in
            (0..<count).map { Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) }
        }
    }

    private func makeOpenAISession(
        _ transport: CloudTestTransport,
        apiKey: String = "sk-test-openai-secret",
        languageHints: [String] = ["en"],
        nearField: Bool = false,
        silenceDebounce: Duration = .milliseconds(40),
        partialStabilityTimeout: Duration = .seconds(30),
        finalResultTimeout: Duration = .seconds(30)
    ) -> OpenAIRealtimeTranscriptionSession {
        OpenAIRealtimeTranscriptionSession(
            apiKey: apiKey,
            request: FastVoiceTranscriptionRequest(sampleRate: 16_000, languageHints: languageHints),
            nearField: nearField,
            transportFactory: { transport },
            readyTimeout: .seconds(10),
            silenceDebounce: silenceDebounce,
            partialStabilityTimeout: partialStabilityTimeout,
            finalResultTimeout: finalResultTimeout
        )
    }

    // MARK: - Models keys and provider resolution

    func testOpenAIAndGeminiHearWithTheModelsKeys() throws {
        let isolated = try IsolatedTestStorage(prefix: "fast-models-key")
        defer { try? isolated.tearDown() }
        let storage = isolated.storage

        XCTAssertNil(FastVoiceTranscriptionStore.keychainAccount(for: .openai))
        XCTAssertNil(FastVoiceTranscriptionStore.keychainAccount(for: .gemini))
        try ModelKeys.save("  sk-openai-models-key  ", for: .openai, storage: storage)
        try ModelKeys.save("AIza-gemini-models-key", for: .gemini, storage: storage)
        XCTAssertEqual(FastVoiceTranscriptionStore.apiKey(for: .openai, storage: storage), "sk-openai-models-key")
        XCTAssertEqual(FastVoiceTranscriptionStore.apiKey(for: .gemini, storage: storage), "AIza-gemini-models-key")

        // Fast Voice's own save and remove never touch the Models keys.
        try FastVoiceTranscriptionStore.saveAPIKey("sk-fast-voice-ignored", for: .openai, storage: storage)
        try FastVoiceTranscriptionStore.saveAPIKey("AIza-fast-voice-ignored", for: .gemini, storage: storage)
        XCTAssertEqual(ModelKeys.key(.openai, storage: storage), "sk-openai-models-key")
        XCTAssertEqual(ModelKeys.key(.gemini, storage: storage), "AIza-gemini-models-key")
        FastVoiceTranscriptionStore.removeAPIKey(for: .openai, storage: storage)
        FastVoiceTranscriptionStore.removeAPIKey(for: .gemini, storage: storage)
        XCTAssertEqual(FastVoiceTranscriptionStore.apiKey(for: .openai, storage: storage), "sk-openai-models-key")
        XCTAssertEqual(FastVoiceTranscriptionStore.apiKey(for: .gemini, storage: storage), "AIza-gemini-models-key")

        let defaultsDump = storage.defaults.dictionaryRepresentation().values.map { "\($0)" }.joined(separator: "\n")
        XCTAssertFalse(defaultsDump.contains("sk-openai-models-key"))
        XCTAssertFalse(defaultsDump.contains("AIza-gemini-models-key"))
    }

    func testWithNoFastVoiceProviderChosenTheModelsCloudKeysAreUsedInOrder() throws {
        let isolated = try IsolatedTestStorage(prefix: "fast-default-provider")
        defer { try? isolated.tearDown() }
        let storage = isolated.storage

        XCTAssertEqual(FastVoiceTranscriptionStore.selectedProvider(in: storage), .system)
        try ModelKeys.save("AIza-gemini", for: .gemini, storage: storage)
        XCTAssertEqual(FastVoiceTranscriptionStore.selectedProvider(in: storage), .gemini)
        try ModelKeys.save("sk-openai", for: .openai, storage: storage)
        XCTAssertEqual(FastVoiceTranscriptionStore.selectedProvider(in: storage), .openai, "OpenAI before Gemini")
        try FastVoiceTranscriptionStore.saveAPIKey("test-bailian", for: .bailian, storage: storage)
        FastVoiceTranscriptionStore.setBailianWorkspaceID("llm-valid01", in: storage)
        XCTAssertEqual(FastVoiceTranscriptionStore.selectedProvider(in: storage), .bailian)
        try FastVoiceTranscriptionStore.saveAPIKey("test-soniox", for: .soniox, storage: storage)
        XCTAssertEqual(FastVoiceTranscriptionStore.selectedProvider(in: storage), .soniox)

        // An explicit choice in Settings always wins.
        FastVoiceTranscriptionStore.setSelectedProvider(.gemini, in: storage)
        XCTAssertEqual(FastVoiceTranscriptionStore.resolveProvider(in: storage), .use(.gemini))
        FastVoiceTranscriptionStore.setSelectedProvider(.openai, in: storage)
        XCTAssertEqual(FastVoiceTranscriptionStore.resolveProvider(in: storage), .use(.openai))
        FastVoiceTranscriptionStore.setSelectedProvider(.system, in: storage)
        XCTAssertEqual(FastVoiceTranscriptionStore.resolveProvider(in: storage), .use(.system))
    }

    func testAChosenCloudProviderWithNoKeyFallsBackOnlyToTheDevice() throws {
        let isolated = try IsolatedTestStorage(prefix: "fast-cloud-missing-key")
        defer { try? isolated.tearDown() }
        let storage = isolated.storage

        FastVoiceTranscriptionStore.setSelectedProvider(.openai, in: storage)
        XCTAssertEqual(
            FastVoiceTranscriptionStore.resolveProvider(in: storage),
            .fallbackToSystem(requested: .openai, reason: .missingAPIKey)
        )
        FastVoiceTranscriptionStore.setSelectedProvider(.gemini, in: storage)
        XCTAssertEqual(
            FastVoiceTranscriptionStore.resolveProvider(in: storage),
            .fallbackToSystem(requested: .gemini, reason: .missingAPIKey)
        )
    }

    func testOnDeviceOnlyNeverOpensAnotherCloudSession() throws {
        let isolated = try IsolatedTestStorage(prefix: "fast-on-device-only")
        defer { try? isolated.tearDown() }
        let storage = isolated.storage
        try ModelKeys.save("sk-openai", for: .openai, storage: storage)
        try ModelKeys.save("AIza-gemini", for: .gemini, storage: storage)
        try FastVoiceTranscriptionStore.saveAPIKey("test-soniox", for: .soniox, storage: storage)

        var cloudSessions = 0
        let registry = FastVoiceTranscriptionRegistry.makeDefault(
            sonioxFactory: { _, _ in
                cloudSessions += 1
                return CloudTestSession(providerKey: .soniox)
            },
            cloudTransportFactory: {
                cloudSessions += 1
                return CloudTestTransport()
            }
        )

        FastVoiceTranscriptionStore.setSelectedProvider(.openai, in: storage)
        let fallback = try registry.makeSessionForCurrentSelection(storage: storage, onDeviceOnly: true)
        XCTAssertEqual(fallback.resolution, .fallbackToSystem(requested: .openai, reason: .cloudFailed))
        XCTAssertEqual(fallback.session.providerKey, .system)
        XCTAssertEqual(cloudSessions, 0)

        // Explicitly on-device stays on-device and is not a fallback.
        FastVoiceTranscriptionStore.setSelectedProvider(.system, in: storage)
        let system = try registry.makeSessionForCurrentSelection(storage: storage, onDeviceOnly: true)
        XCTAssertEqual(system.resolution, .use(.system))
        XCTAssertEqual(cloudSessions, 0)
    }

    func testProviderSessionIsBuiltForTheChosenModelsKeyProvider() throws {
        let isolated = try IsolatedTestStorage(prefix: "fast-registry-builds")
        defer { try? isolated.tearDown() }
        let storage = isolated.storage
        try ModelKeys.save("sk-openai", for: .openai, storage: storage)
        try ModelKeys.save("AIza-gemini", for: .gemini, storage: storage)
        var transports: [CloudTestTransport] = []
        let registry = FastVoiceTranscriptionRegistry.makeDefault(cloudTransportFactory: {
            let transport = CloudTestTransport()
            transports.append(transport)
            return transport
        })

        FastVoiceTranscriptionStore.setSelectedProvider(.openai, in: storage)
        let openai = try registry.makeSessionForCurrentSelection(storage: storage)
        XCTAssertEqual(openai.resolution, .use(.openai))
        XCTAssertEqual(openai.session.providerKey, .openai)
        XCTAssertTrue(openai.session is OpenAIRealtimeTranscriptionSession)

        FastVoiceTranscriptionStore.setSelectedProvider(.gemini, in: storage)
        let gemini = try registry.makeSessionForCurrentSelection(storage: storage)
        XCTAssertEqual(gemini.resolution, .use(.gemini))
        XCTAssertEqual(gemini.session.providerKey, .gemini)
        XCTAssertTrue(gemini.session is GeminiLiveTranscriptionSession)
        XCTAssertTrue(transports.isEmpty)
    }

    // MARK: - OpenAI

    func testOpenAILanguageHintsKeepEnglishOnlyOnAnEnglishPhone() {
        XCTAssertEqual(OpenAIRealtimeTranscriptionSession.languages(for: ["en", "zh"]), ["en"])
        XCTAssertEqual(OpenAIRealtimeTranscriptionSession.languages(for: ["zh", "en"]), ["zh", "en"])
        XCTAssertEqual(OpenAIRealtimeTranscriptionSession.languages(for: ["fr", "en", "zh", "de"]), ["fr", "en", "zh"])
        XCTAssertEqual(OpenAIRealtimeTranscriptionSession.languages(for: []), ["en"])
    }

    func testOpenAIStartSendsLiveTranscriptionSettingsOverItsKey() async throws {
        let transport = CloudTestTransport()
        let session = makeOpenAISession(transport, languageHints: ["en", "zh"])
        var errors: [Error] = []
        try await session.start(onPartial: { _ in }, onFinal: { _ in }, onError: { errors.append($0) })
        defer { session.cancel() }

        let request = try XCTUnwrap(transport.connectedRequest)
        XCTAssertEqual(request.url, OpenAIRealtimeTranscriptionSession.endpoint)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test-openai-secret")
        XCTAssertEqual(transport.sentTexts.count, 1)
        let event = try XCTUnwrap(object(transport.sentTexts[0]))
        XCTAssertEqual(event["type"] as? String, "session.update")
        let sessionJSON = try XCTUnwrap(event["session"] as? [String: Any])
        XCTAssertEqual(sessionJSON["type"] as? String, "transcription")
        let audio = try XCTUnwrap(sessionJSON["audio"] as? [String: Any])
        let input = try XCTUnwrap(audio["input"] as? [String: Any])
        let format = try XCTUnwrap(input["format"] as? [String: Any])
        XCTAssertEqual(format["type"] as? String, "audio/pcm")
        XCTAssertEqual(format["rate"] as? Int, 24_000)
        XCTAssertTrue(input["turn_detection"] is NSNull)
        let transcription = try XCTUnwrap(input["transcription"] as? [String: Any])
        XCTAssertEqual(transcription["model"] as? String, "gpt-live-transcribe")
        XCTAssertEqual(transcription["languages"] as? [String], ["en"])
        let keywords = try XCTUnwrap(transcription["keywords"] as? [String])
        XCTAssertTrue(keywords.contains("Ishoki"))
        XCTAssertTrue(keywords.contains("YouTube"))
        XCTAssertNotNil(transcription["prompt"] as? String)
        let noise = try XCTUnwrap(input["noise_reduction"] as? [String: Any])
        XCTAssertEqual(noise["type"] as? String, "far_field", "the iPhone's own microphone and a car are far-field")

        // A wired headset's microphone is near-field.
        let near = try XCTUnwrap(object(try OpenAIRealtimeTranscriptionSession.sessionUpdateJSON(
            languages: ["en"], nearField: true, plain: false
        )))
        let nearSession = try XCTUnwrap(near["session"] as? [String: Any])
        let nearAudio = try XCTUnwrap(nearSession["audio"] as? [String: Any])
        let nearInput = try XCTUnwrap(nearAudio["input"] as? [String: Any])
        XCTAssertEqual((nearInput["noise_reduction"] as? [String: Any])?["type"] as? String, "near_field")

        // A session ready, then audio in: 100 ms at 16 kHz leaves as 24 kHz audio.
        transport.push(#"{"type":"session.updated","session":{}}"#)
        session.append(constantPCM(samples: 1_600, value: 800))
        try await waitUntil("resampled audio sent") { self.appendedAudio(transport).count == 4_798 }
        XCTAssertEqual(samples(appendedAudio(transport)).first, 800)
        XCTAssertTrue(errors.isEmpty)
    }

    func testResamplerCarriesSamplesAcrossChunks() {
        var whole = PCM16Resampler(from: 16_000, to: 24_000)
        let single = whole.process(constantPCM(samples: 1_600, value: 1_000))

        var chunked = PCM16Resampler(from: 16_000, to: 24_000)
        let first = chunked.process(constantPCM(samples: 800, value: 1_000))
        let second = chunked.process(constantPCM(samples: 800, value: 1_000))
        XCTAssertEqual(first + second, single, "no click or lost sample between chunks")
        XCTAssertEqual(single.count / 2, 2_399, "one sample short of 24 kHz for 100 ms awaits the next input")
        XCTAssertTrue(samples(single).allSatisfy { abs(Int($0) - 1_000) <= 1 })

        // A ramp keeps its order, so a rising tone is not reversed.
        var ramp = PCM16Resampler(from: 16_000, to: 24_000)
        let pcm = samplesData((0..<1_600).map { Int16($0 - 800) * 20 })
        let out = samples(ramp.process(pcm))
        XCTAssertEqual(out.first, -16_000)
        XCTAssertTrue(zip(out, out.dropFirst()).allSatisfy { $0.0 <= $0.1 + 1 }, "monotonic")
    }

    private func samplesData(_ values: [Int16]) -> Data {
        var data = Data(capacity: values.count * 2)
        for value in values {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }

    func testOpenAIPartialThenCommitThenFinalAndTrailingAudio() async throws {
        let transport = CloudTestTransport()
        let session = makeOpenAISession(transport)
        var partials: [String] = []
        var finals: [String] = []
        var errors: [Error] = []
        var trailing: Data?
        try await session.start(
            onPartial: { partials.append($0) },
            onFinal: { text in
                finals.append(text)
                trailing = session.takeNextUtterancePCM()
            },
            onError: { errors.append($0) }
        )
        defer { session.cancel() }

        transport.push(#"{"type":"session.updated","session":{}}"#)
        session.append(constantPCM(samples: 1_600, value: 800))
        transport.push(#"{"type":"conversation.item.input_audio_transcription.delta","item_id":"item_1","content_index":0,"delta":"Open You"}"#)
        try await waitUntil("partial heard") { partials == ["Open You"] }
        try await waitUntil("pause commits the request") { !self.events(transport, type: "input_audio_buffer.commit").isEmpty }

        // Words after the request ended stay for the next request and are not sent after the commit.
        let next = Data([0x21, 0x43, 0x65, 0x87])
        let sentBeforeTrailing = transport.sentTexts.count
        session.append(next)
        transport.push(#"{"type":"input_audio_buffer.committed","item_id":"item_1"}"#)
        transport.push(#"{"type":"conversation.item.input_audio_transcription.completed","item_id":"item_1","content_index":0,"transcript":"Open YouTube."}"#)
        try await waitUntil("final") { finals == ["Open YouTube."] }
        XCTAssertEqual(trailing, next)
        XCTAssertEqual(transport.sentTexts.count, sentBeforeTrailing, "nothing is sent after the commit")
        XCTAssertTrue(errors.isEmpty)
        XCTAssertEqual(partials, ["Open You"])
    }

    func testOpenAINoiseCommitKeepsListeningWithoutAnError() async throws {
        let transport = CloudTestTransport()
        let session = makeOpenAISession(transport)
        var partials: [String] = []
        var finals: [String] = []
        var errors: [Error] = []
        try await session.start(
            onPartial: { partials.append($0) },
            onFinal: { finals.append($0) },
            onError: { errors.append($0) }
        )
        defer { session.cancel() }

        transport.push(#"{"type":"session.updated","session":{}}"#)
        transport.push(#"{"type":"conversation.item.input_audio_transcription.delta","item_id":"item_1","content_index":0,"delta":"Open"}"#)
        try await waitUntil("partial") { partials == ["Open"] }
        try await waitUntil("first commit") { self.events(transport, type: "input_audio_buffer.commit").count == 1 }
        transport.push(#"{"type":"input_audio_buffer.committed","item_id":"item_1"}"#)
        transport.push(#"{"type":"conversation.item.input_audio_transcription.completed","item_id":"item_1","content_index":0,"transcript":""}"#)

        // Nothing was in it: no request, no error, and the next words are heard on the same session.
        transport.push(#"{"type":"conversation.item.input_audio_transcription.delta","item_id":"item_2","content_index":0,"delta":"Open Notes"}"#)
        try await waitUntil("next partial") { partials.last == "Open Notes" }
        try await waitUntil("second commit") { self.events(transport, type: "input_audio_buffer.commit").count == 2 }
        transport.push(#"{"type":"input_audio_buffer.committed","item_id":"item_2"}"#)
        transport.push(#"{"type":"conversation.item.input_audio_transcription.completed","item_id":"item_2","content_index":0,"transcript":"Open Notes."}"#)
        try await waitUntil("final") { finals == ["Open Notes."] }
        XCTAssertTrue(errors.isEmpty)
    }

    func testOpenAIFailedCommitEventKeepsListeningQuietly() async throws {
        let transport = CloudTestTransport()
        let session = makeOpenAISession(transport)
        var partials: [String] = []
        var finals: [String] = []
        var errors: [Error] = []
        try await session.start(
            onPartial: { partials.append($0) },
            onFinal: { finals.append($0) },
            onError: { errors.append($0) }
        )
        defer { session.cancel() }

        transport.push(#"{"type":"session.updated","session":{}}"#)
        transport.push(#"{"type":"conversation.item.input_audio_transcription.delta","item_id":"item_1","content_index":0,"delta":"Hmm"}"#)
        try await waitUntil("partial") { partials == ["Hmm"] }
        try await waitUntil("commit") { !self.events(transport, type: "input_audio_buffer.commit").isEmpty }
        transport.push(#"{"type":"input_audio_buffer.committed","item_id":"item_1"}"#)
        transport.push(#"{"type":"conversation.item.input_audio_transcription.failed","item_id":"item_1","content_index":0,"error":{"type":"server_error","code":"transcription_failed","message":"failed"}}"#)

        transport.push(#"{"type":"conversation.item.input_audio_transcription.delta","item_id":"item_2","content_index":0,"delta":"Back"}"#)
        try await waitUntil("after failure") { partials.last == "Back" }
        XCTAssertTrue(finals.isEmpty)
        XCTAssertTrue(errors.isEmpty)
    }

    func testOpenAIUnknownSettingRetriesWithPlainSetupThenReportsRejected() async throws {
        let transport = CloudTestTransport()
        let session = makeOpenAISession(transport)
        var errors: [Error] = []
        try await session.start(onPartial: { _ in }, onFinal: { _ in }, onError: { errors.append($0) })
        defer { session.cancel() }

        transport.push(#"{"type":"error","error":{"type":"invalid_request_error","code":"unknown_parameter","message":"Unknown parameter: 'session.audio.input.transcription.keywords'."}}"#)
        try await waitUntil("plain retry") { transport.sentTexts.count == 2 }
        XCTAssertTrue(errors.isEmpty, "the retry is silent")
        let plain = try XCTUnwrap(object(transport.sentTexts[1]))
        let sessionJSON = try XCTUnwrap(plain["session"] as? [String: Any])
        let input = try XCTUnwrap((sessionJSON["audio"] as? [String: Any])?["input"] as? [String: Any])
        let transcription = try XCTUnwrap(input["transcription"] as? [String: Any])
        XCTAssertEqual(transcription["model"] as? String, "gpt-live-transcribe")
        XCTAssertNil(transcription["keywords"])
        XCTAssertNil(transcription["languages"])
        XCTAssertNil(transcription["prompt"])
        XCTAssertNil(input["noise_reduction"])
        XCTAssertTrue(input["turn_detection"] is NSNull)

        // The plain setup is refused too: now the owner is told, once.
        transport.push(#"{"type":"error","error":{"type":"invalid_request_error","code":"invalid_parameter","message":"Bad request: model not available."}}"#)
        try await waitUntil("rejected") { errors.count == 1 }
        XCTAssertEqual(errors.first as? CloudTranscriptionError, .rejected(provider: "OpenAI", message: "Bad request: model not available."))
    }

    func testOpenAIInvalidKeyIsReportedOnceWithoutTheKey() async throws {
        let apiKey = "sk-test-openai-secret-123"
        let transport = CloudTestTransport()
        let session = makeOpenAISession(transport, apiKey: apiKey)
        var errors: [Error] = []
        try await session.start(onPartial: { _ in }, onFinal: { _ in }, onError: { errors.append($0) })
        defer { session.cancel() }

        transport.push(#"{"type":"error","error":{"type":"invalid_request_error","code":"invalid_api_key","message":"Incorrect API key provided: \#(apiKey). You can find your API key at https://platform.openai.com."}}"#)
        try await waitUntil("unauthorized") { errors.count == 1 }
        XCTAssertEqual(errors.first as? CloudTranscriptionError, .unauthorized(provider: "OpenAI"))
        XCTAssertFalse(errors[0].localizedDescription.contains(apiKey))
    }

    func testOpenAISessionExpiryUsesWhatWasHeardOrReconnects() async throws {
        // Words heard before the hour-long connection ends are the request.
        do {
            let transport = CloudTestTransport()
            let session = makeOpenAISession(transport)
            var partials: [String] = []
            var finals: [String] = []
            var errors: [Error] = []
            try await session.start(onPartial: { partials.append($0) }, onFinal: { finals.append($0) }, onError: { errors.append($0) })
            defer { session.cancel() }
            transport.push(#"{"type":"session.updated","session":{}}"#)
            transport.push(#"{"type":"conversation.item.input_audio_transcription.delta","item_id":"item_1","content_index":0,"delta":"Open Maps"}"#)
            try await waitUntil("partial") { partials == ["Open Maps"] }
            transport.push(#"{"type":"error","error":{"type":"invalid_request_error","code":"session_expired","message":"Your session hit the maximum duration of 60 minutes."}}"#)
            try await waitUntil("final from the words heard") { finals == ["Open Maps"] }
            XCTAssertTrue(errors.isEmpty)
        }
        // Nothing heard: not an error, the next connection is made at once.
        do {
            let transport = CloudTestTransport()
            let session = makeOpenAISession(transport)
            var errors: [Error] = []
            try await session.start(onPartial: { _ in }, onFinal: { _ in }, onError: { errors.append($0) })
            defer { session.cancel() }
            transport.push(#"{"type":"session.updated","session":{}}"#)
            transport.push(#"{"type":"error","error":{"type":"invalid_request_error","code":"session_expired","message":"Your session hit the maximum duration of 60 minutes."}}"#)
            try await waitUntil("expired") { errors.count == 1 }
            XCTAssertEqual(errors.first as? CloudTranscriptionError, .expired(provider: "OpenAI"))
        }
    }

    func testOpenAICommitTimeoutUsesTheWordsAlreadyHeard() async throws {
        let transport = CloudTestTransport()
        let session = makeOpenAISession(
            transport,
            partialStabilityTimeout: .seconds(2),
            finalResultTimeout: .milliseconds(120)
        )
        var finals: [String] = []
        var errors: [Error] = []
        try await session.start(onPartial: { _ in }, onFinal: { finals.append($0) }, onError: { errors.append($0) })
        defer { session.cancel() }
        transport.push(#"{"type":"session.updated","session":{}}"#)
        transport.push(#"{"type":"conversation.item.input_audio_transcription.delta","item_id":"item_1","content_index":0,"delta":"Open You"}"#)
        try await waitUntil("commit") { !self.events(transport, type: "input_audio_buffer.commit").isEmpty }
        try await waitUntil("final from the partial") { finals == ["Open You"] }
        XCTAssertTrue(errors.isEmpty)
    }

    // MARK: - Gemini

    func testGeminiSetupIsTranscriptionOnlyAndCarriesTheLanguage() throws {
        XCTAssertEqual(
            GeminiLiveTranscriptionSession.languageCodes(for: ["en", "zh"], locale: Locale(identifier: "en_AU")),
            ["en-AU"]
        )
        XCTAssertEqual(
            GeminiLiveTranscriptionSession.languageCodes(for: ["zh", "en"], locale: Locale(identifier: "zh_CN")),
            ["zh-CN", "en-US"]
        )
        XCTAssertTrue(GeminiLiveTranscriptionSession.instructions.contains("Never answer"))
        XCTAssertTrue(GeminiLiveTranscriptionSession.instructions.contains("stay silent"))

        let event = try XCTUnwrap(object(try GeminiLiveTranscriptionSession.setupJSON(
            model: "gemini-4-live", languageCodes: ["en-AU"], plain: false
        )))
        let setup = try XCTUnwrap(event["setup"] as? [String: Any])
        XCTAssertEqual(setup["model"] as? String, "models/gemini-4-live")
        XCTAssertEqual((setup["generationConfig"] as? [String: Any])?["responseModalities"] as? [String], ["AUDIO"])
        XCTAssertEqual(
            ((setup["systemInstruction"] as? [String: Any])?["parts"] as? [[String: Any]])?.first?["text"] as? String,
            GeminiLiveTranscriptionSession.instructions
        )
        let transcription = try XCTUnwrap(setup["inputAudioTranscription"] as? [String: Any])
        XCTAssertEqual(transcription["languageCodes"] as? [String], ["en-AU"])
        XCTAssertTrue((transcription["customVocabulary"] as? [String])?.contains("Ishoki") == true)
        XCTAssertEqual((setup["proactivity"] as? [String: Any])?["proactiveAudio"] as? Bool, true)
        let detection = try XCTUnwrap(
            (setup["realtimeInputConfig"] as? [String: Any])?["automaticActivityDetection"] as? [String: Any]
        )
        XCTAssertEqual(detection["disabled"] as? Bool, false)
        XCTAssertEqual(detection["startOfSpeechSensitivity"] as? String, "START_SENSITIVITY_LOW")
        XCTAssertEqual(detection["endOfSpeechSensitivity"] as? String, "END_SENSITIVITY_LOW")
        XCTAssertEqual(detection["silenceDurationMs"] as? Int, 700)
        XCTAssertEqual(detection["prefixPaddingMs"] as? Int, 300)

        // The plain setup Standard Voice uses: only the model, the format, VAD and the silent instruction.
        let plain = try XCTUnwrap(object(try GeminiLiveTranscriptionSession.setupJSON(
            model: "gemini-4-live", languageCodes: ["en-AU"], plain: true
        )))
        let plainSetup = try XCTUnwrap(plain["setup"] as? [String: Any])
        let plainTranscription = try XCTUnwrap(plainSetup["inputAudioTranscription"] as? [String: Any])
        XCTAssertNil(plainTranscription["languageCodes"])
        XCTAssertNil(plainTranscription["customVocabulary"])
        XCTAssertNil(plainSetup["proactivity"])
        XCTAssertEqual(
            ((plainSetup["realtimeInputConfig"] as? [String: Any])?["automaticActivityDetection"] as? [String: Any])?["silenceDurationMs"] as? Int,
            500
        )
    }

    private func makeGeminiSession(
        _ transport: CloudTestTransport,
        apiKey: String = "test-gemini-key",
        models: [String] = [GeminiVoiceAdapter.defaultModel, GeminiVoiceAdapter.fallbackModel],
        finalGrace: Duration = .milliseconds(40),
        partialStabilityTimeout: Duration = .seconds(2)
    ) -> GeminiLiveTranscriptionSession {
        GeminiLiveTranscriptionSession(
            apiKey: apiKey,
            request: FastVoiceTranscriptionRequest(sampleRate: 16_000, languageHints: ["en"], locale: Locale(identifier: "en_AU")),
            models: models,
            transportFactory: { transport },
            setupTimeout: .seconds(2),
            finalGrace: finalGrace,
            partialStabilityTimeout: partialStabilityTimeout
        )
    }

    func testGeminiStreamsAudioAndEndsTheRequestWhenSpeechEnds() async throws {
        let transport = CloudTestTransport()
        let session = makeGeminiSession(transport, finalGrace: .milliseconds(300))
        var partials: [String] = []
        var finals: [String] = []
        var errors: [Error] = []
        var trailing: Data?
        let start = Task {
            try await session.start(
                onPartial: { partials.append($0) },
                onFinal: { text in
                    finals.append(text)
                    trailing = session.takeNextUtterancePCM()
                },
                onError: { errors.append($0) }
            )
        }
        defer {
            session.cancel()
            start.cancel()
        }
        try await waitUntil("setup sent") { transport.sentTexts.count == 1 }
        let request = try XCTUnwrap(transport.connectedRequest)
        XCTAssertEqual(request.url?.absoluteString, GeminiVoiceAdapter.endpoint)
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "test-gemini-key")
        let setupEvent = try XCTUnwrap(object(transport.sentTexts[0]))
        let setup = try XCTUnwrap(setupEvent["setup"] as? [String: Any])
        XCTAssertEqual(setup["model"] as? String, "models/gemini-4-live")
        XCTAssertEqual(
            (setup["inputAudioTranscription"] as? [String: Any])?["languageCodes"] as? [String],
            ["en-AU"]
        )

        // Audio heard before Gemini finishes setting up is kept and sent.
        session.append(Data([1, 2, 3, 4]))
        transport.push(#"{"setupComplete":{}}"#)
        try await start.value
        try await waitUntil("audio sent") {
            transport.sentTexts.compactMap { self.object($0) }.contains { $0["realtimeInput"] != nil }
        }
        let audioEvent = try XCTUnwrap(
            transport.sentTexts.compactMap { self.object($0) }.first { $0["realtimeInput"] != nil }
        )
        let audio = try XCTUnwrap((audioEvent["realtimeInput"] as? [String: Any])?["audio"] as? [String: Any])
        XCTAssertEqual(audio["mimeType"] as? String, "audio/pcm;rate=16000")
        XCTAssertEqual((audio["data"] as? String).flatMap { Data(base64Encoded: $0) }, Data([1, 2, 3, 4]))

        transport.push(#"{"serverContent":{"interimInputTranscription":{"text":"Open"}}}"#)
        try await waitUntil("interim partial") { partials == ["Open"] }
        transport.push(#"{"serverContent":{"inputTranscription":{"text":"Open YouTube."}}}"#)
        try await waitUntil("heard words") { partials.last == "Open YouTube." }

        let capture = VoiceLogCapture("gemini-ending")
        transport.push(#"{"voiceActivity":{"type":"ACTIVITY_END"}}"#)
        try await waitUntil("ending") { capture.lines().contains { $0.contains("state=ending") } }
        let next = Data([0x21, 0x43, 0x65, 0x87])
        session.append(next)
        try await waitUntil("final at end of speech") { finals == ["Open YouTube."] }
        XCTAssertEqual(trailing, next)
        XCTAssertTrue(errors.isEmpty)
    }

    func testGeminiDropsARecordingWithNoWordsAndKeepsListening() async throws {
        let transport = CloudTestTransport()
        let session = makeGeminiSession(transport)
        var partials: [String] = []
        var finals: [String] = []
        var errors: [Error] = []
        let start = Task {
            try await session.start(onPartial: { partials.append($0) }, onFinal: { finals.append($0) }, onError: { errors.append($0) })
        }
        defer {
            session.cancel()
            start.cancel()
        }
        try await waitUntil("setup sent") { transport.sentTexts.count == 1 }
        transport.push(#"{"setupComplete":{}}"#)
        try await start.value

        // Noise that Gemini heard as the end of a sentence with nothing in it: no request, no error.
        transport.push(#"{"voiceActivity":{"type":"ACTIVITY_END"}}"#)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertTrue(finals.isEmpty)
        XCTAssertTrue(errors.isEmpty)

        // Speech again on the same session.
        transport.push(#"{"voiceActivity":{"type":"ACTIVITY_START"}}"#)
        transport.push(#"{"serverContent":{"interimInputTranscription":{"text":"Back"}}}"#)
        try await waitUntil("partial after noise") { partials == ["Back"] }
        transport.push(#"{"voiceActivity":{"type":"ACTIVITY_END"}}"#)
        try await waitUntil("final") { finals == ["Back"] }
        XCTAssertTrue(errors.isEmpty)
    }

    func testGeminiSetupFallsBackToPlainThenTheOtherModel() async throws {
        var transports: [CloudTestTransport] = []
        let session = GeminiLiveTranscriptionSession(
            apiKey: "test-gemini-key",
            request: FastVoiceTranscriptionRequest(sampleRate: 16_000, languageHints: ["en"], locale: Locale(identifier: "en_US")),
            transportFactory: {
                let transport = CloudTestTransport()
                transports.append(transport)
                return transport
            },
            setupTimeout: .seconds(2),
            finalGrace: .milliseconds(40),
            partialStabilityTimeout: .seconds(2)
        )
        var errors: [Error] = []
        let start = Task {
            try await session.start(onPartial: { _ in }, onFinal: { _ in }, onError: { errors.append($0) })
        }
        defer {
            session.cancel()
            start.cancel()
        }

        try await waitUntil("first setup") { transports.count == 1 && transports[0].sentTexts.count == 1 }
        let first = try XCTUnwrap(object(transports[0].sentTexts[0]))
        XCTAssertNotNil((first["setup"] as? [String: Any])?["proactivity"])
        XCTAssertNotNil(((first["setup"] as? [String: Any])?["inputAudioTranscription"] as? [String: Any])?["customVocabulary"])

        transports[0].push(#"{"error":{"code":400,"message":"Invalid JSON payload received. Unknown name \"customVocabulary\"."}}"#)
        try await waitUntil("plain retry") { transports.count == 2 && transports[1].sentTexts.count == 1 }
        let second = try XCTUnwrap(object(transports[1].sentTexts[0]))
        let secondSetup = try XCTUnwrap(second["setup"] as? [String: Any])
        XCTAssertEqual(secondSetup["model"] as? String, "models/gemini-4-live")
        XCTAssertNil(secondSetup["proactivity"])
        XCTAssertNil((secondSetup["inputAudioTranscription"] as? [String: Any])?["customVocabulary"])

        transports[1].push(#"{"error":{"code":400,"message":"Model is not supported."}}"#)
        try await waitUntil("fallback model") { transports.count == 3 && transports[2].sentTexts.count == 1 }
        let third = try XCTUnwrap(object(transports[2].sentTexts[0]))
        XCTAssertEqual((third["setup"] as? [String: Any])?["model"] as? String, "models/gemini-3.8-live")

        transports[2].push(#"{"setupComplete":{}}"#)
        try await start.value
        XCTAssertTrue(errors.isEmpty)
    }

    func testGeminiRefusedKeyStopsAtOnce() async throws {
        var transports: [CloudTestTransport] = []
        let session = GeminiLiveTranscriptionSession(
            apiKey: "AIza-refused-key",
            transportFactory: {
                let transport = CloudTestTransport()
                transports.append(transport)
                return transport
            },
            setupTimeout: .seconds(2)
        )
        defer { session.cancel() }
        let start = Task {
            try await session.start(onPartial: { _ in }, onFinal: { _ in }, onError: { _ in })
        }
        try await waitUntil("setup sent") { transports.count == 1 && transports[0].sentTexts.count == 1 }
        transports[0].push(#"{"error":{"code":401,"message":"Request had invalid authentication credentials."}}"#)
        do {
            try await start.value
            XCTFail("Expected the key to be refused")
        } catch {
            XCTAssertEqual(error as? CloudTranscriptionError, .unauthorized(provider: "Gemini"))
        }
        XCTAssertEqual(transports.count, 1, "no plain retry and no other model with a refused key")
    }

    func testGeminiGoAwayEndsWithWordsHeardOrAsksForANewConnection() async throws {
        // The server is about to close the connection (about every ten minutes): words heard are the request.
        do {
            let transport = CloudTestTransport()
            let session = makeGeminiSession(transport)
            var partials: [String] = []
            var finals: [String] = []
            var errors: [Error] = []
            let start = Task {
                try await session.start(onPartial: { partials.append($0) }, onFinal: { finals.append($0) }, onError: { errors.append($0) })
            }
            defer {
                session.cancel()
                start.cancel()
            }
            try await waitUntil("setup sent") { transport.sentTexts.count == 1 }
            transport.push(#"{"setupComplete":{}}"#)
            try await start.value
            transport.push(#"{"serverContent":{"interimInputTranscription":{"text":"Open Maps"}}}"#)
            try await waitUntil("partial") { partials == ["Open Maps"] }
            transport.push(#"{"goAway":{"timeLeft":"10s"}}"#)
            try await waitUntil("final") { finals == ["Open Maps"] }
            XCTAssertTrue(errors.isEmpty)
        }
        // Nothing heard: not an error, a new connection is asked for at once.
        do {
            let transport = CloudTestTransport()
            let session = makeGeminiSession(transport)
            var errors: [Error] = []
            let start = Task {
                try await session.start(onPartial: { _ in }, onFinal: { _ in }, onError: { errors.append($0) })
            }
            defer {
                session.cancel()
                start.cancel()
            }
            try await waitUntil("setup sent") { transport.sentTexts.count == 1 }
            transport.push(#"{"setupComplete":{}}"#)
            try await start.value
            transport.push(#"{"goAway":{"timeLeft":"10s"}}"#)
            try await waitUntil("expired") { errors.count == 1 }
            XCTAssertEqual(errors.first as? CloudTranscriptionError, .expired(provider: "Gemini"))
        }
    }

    func testGeminiErrorNeverShowsTheKey() async throws {
        let apiKey = "AIza-gemini-secret-value"
        let transport = CloudTestTransport()
        let session = makeGeminiSession(transport, apiKey: apiKey)
        var errors: [Error] = []
        let start = Task {
            try await session.start(onPartial: { _ in }, onFinal: { _ in }, onError: { errors.append($0) })
        }
        defer {
            session.cancel()
            start.cancel()
        }
        try await waitUntil("setup sent") { transport.sentTexts.count == 1 }
        transport.push(#"{"setupComplete":{}}"#)
        try await start.value
        transport.push(#"{"error":{"code":500,"message":"Internal error for key \#(apiKey)"}}"#)
        try await waitUntil("error") { errors.count == 1 }
        XCTAssertFalse(errors[0].localizedDescription.contains(apiKey))
        XCTAssertNotNil(errors[0] as? CloudTranscriptionError)
    }
}
