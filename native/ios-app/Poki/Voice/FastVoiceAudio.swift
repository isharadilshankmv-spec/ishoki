import AVFoundation
import Foundation
import UIKit
import os

/// Pure value-type policy shared across Poki voice capture paths to yield the microphone to external
/// media playback and avoid reclaiming `.playAndRecord` when another app owns audio.
struct VoiceAudioSessionPolicy: Sendable {
    struct SessionAudioState: Equatable, Sendable {
        let isOtherAudioPlaying: Bool
        let secondaryAudioShouldBeSilencedHint: Bool

        static let idle = SessionAudioState(
            isOtherAudioPlaying: false,
            secondaryAudioShouldBeSilencedHint: false
        )

        @MainActor
        static func live(_ session: AVAudioSession = .sharedInstance()) -> SessionAudioState {
            SessionAudioState(
                isOtherAudioPlaying: session.isOtherAudioPlaying,
                secondaryAudioShouldBeSilencedHint: session.secondaryAudioShouldBeSilencedHint
            )
        }
    }

    enum InterruptionAction: Equatable, Sendable {
        case releaseSession
        case resumeCapture
        case remainReleased
    }

    private(set) var yieldedToExternalMedia = false

    mutating func reset() {
        yieldedToExternalMedia = false
    }

    mutating func handleInterruptionBegan(sessionState: SessionAudioState) -> InterruptionAction {
        if sessionState.isOtherAudioPlaying || sessionState.secondaryAudioShouldBeSilencedHint {
            yieldedToExternalMedia = true
        }
        return .releaseSession
    }

    mutating func handleSecondaryAudioHint(
        type: AVAudioSession.SilenceSecondaryAudioHintType
    ) -> InterruptionAction {
        switch type {
        case .begin:
            yieldedToExternalMedia = true
            return .releaseSession
        case .end:
            // Do not reclaim the microphone automatically after external media stops.
            return .remainReleased
        @unknown default:
            return .remainReleased
        }
    }

    mutating func handleInterruptionEnded(
        optionsRawValue: UInt?,
        sessionState: SessionAudioState
    ) -> InterruptionAction {
        if sessionState.isOtherAudioPlaying || sessionState.secondaryAudioShouldBeSilencedHint {
            yieldedToExternalMedia = true
            return .remainReleased
        }
        if let optionsRawValue {
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsRawValue)
            guard options.contains(.shouldResume) else {
                return .remainReleased
            }
            yieldedToExternalMedia = false
            return .resumeCapture
        }
        if yieldedToExternalMedia {
            return .remainReleased
        }
        return .resumeCapture
    }

    func shouldAllowEngineConfigurationRestart(sessionState: SessionAudioState) -> Bool {
        !yieldedToExternalMedia
            && !sessionState.isOtherAudioPlaying
            && !sessionState.secondaryAudioShouldBeSilencedHint
    }

    static func interruptionType(from userInfo: [AnyHashable: Any]?) -> AVAudioSession.InterruptionType? {
        guard let raw = userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt else { return nil }
        return AVAudioSession.InterruptionType(rawValue: raw)
    }

    static func interruptionOptionsRawValue(from userInfo: [AnyHashable: Any]?) -> UInt? {
        userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
    }

    static func secondaryAudioHintType(
        from userInfo: [AnyHashable: Any]?
    ) -> AVAudioSession.SilenceSecondaryAudioHintType? {
        guard let raw = userInfo?[AVAudioSessionSilenceSecondaryAudioHintTypeKey] as? UInt else { return nil }
        return AVAudioSession.SilenceSecondaryAudioHintType(rawValue: raw)
    }
}

@MainActor
protocol FastVoiceAudioSessionAdapter: AnyObject {
    func requestRecordingAccess() async -> Bool
    func configureForCapture() throws
    func configureForBackgroundCapture() throws
    func deactivateNotifyingOthers()
    func currentSessionState() -> VoiceAudioSessionPolicy.SessionAudioState
}

extension FastVoiceAudioSessionAdapter {
    func configureForBackgroundCapture() throws { try configureForCapture() }
}

@MainActor
final class SystemFastVoiceAudioSessionAdapter: FastVoiceAudioSessionAdapter {
    private let session: AVAudioSession
    private var ownsVoiceLinkActivation = false

    init(session: AVAudioSession = .sharedInstance()) {
        self.session = session
    }

    func requestRecordingAccess() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return true
        case .undetermined: return await AVAudioApplication.requestRecordPermission()
        default: return false
        }
    }

    func configureForBackgroundCapture() throws {
        // Match OpeningVoiceAudio's activation and balance its WebRTC activation count on release.
        try VoiceLink.deactivateAudioSessionIfActive()
        // Over music the session mixes: a session that would stop the music cannot start in the
        // background (Siri) while it plays.
        try VoiceLink.activateAudioSession(configure: true, mixWithOthers: VoiceHandsFree.listensOverMusic())
        ownsVoiceLinkActivation = true
    }

    func configureForCapture() throws {
        // Release any lingering WebRTC RTCAudioSession left active by a prior Standard Voice session
        // so VoiceProcessingIO cannot collide with AVAudioEngine or produce zero_input PCM.
        try VoiceLink.deactivateAudioSessionIfActive()
        // Over music (VoiceHandsFree) it mixes with the other audio instead of stopping it, in voice chat
        // mode so voice processing (SystemFastVoiceAudioEngineAdapter) takes the music, a video on this
        // iPhone and the noise out of what the microphone hears, as Dictation does. Without it, a YouTube
        // video's sound came through as words and every request was cut off.
        if VoiceHandsFree.listensOverMusic() {
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: VoiceHandsFree.overMusicOptions)
        } else {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        }
        do {
            try session.setPreferredIOBufferDuration(0.02)
        } catch {
            AppLog.shared.add("voice", "fast voice buffer preference code=\((error as NSError).code) \(VoiceAudioSessionSnapshot.current().summary)")
        }
        try session.setActive(true)
        if session.inputNumberOfChannels > 1 {
            do {
                try session.setPreferredInputNumberOfChannels(1)
            } catch {
                AppLog.shared.add("voice", "fast voice mono preference code=\((error as NSError).code) \(VoiceAudioSessionSnapshot.current().summary)")
            }
        }
    }

    func deactivateNotifyingOthers() {
        if ownsVoiceLinkActivation {
            ownsVoiceLinkActivation = false
            VoiceLink.deactivateAudioSession()
            return
        }
        do {
            try session.setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            AppLog.shared.add("voice", "fast voice deactivate code=\((error as NSError).code) \(VoiceAudioSessionSnapshot.current().summary)")
        }
    }

    func currentSessionState() -> VoiceAudioSessionPolicy.SessionAudioState {
        VoiceAudioSessionPolicy.SessionAudioState.live(session)
    }
}

@MainActor
protocol FastVoiceAudioEngineAdapter: AnyObject {
    var hasSustainedSilence: Bool { get }
    var configurationChangeSource: AnyObject? { get }
    func start(sampleRate: Double, onFailure: @escaping @MainActor (Error) -> Void, onPCM: @escaping @MainActor (Data) -> Void) throws
    func stop()
    /// The next start listens without voice processing, as it gave silence on this route. False when
    /// this capture was not using it, so there is nothing else to try.
    func dropVoiceProcessing() -> Bool
}

extension FastVoiceAudioEngineAdapter {
    var hasSustainedSilence: Bool { false }
    var configurationChangeSource: AnyObject? { nil }
    func dropVoiceProcessing() -> Bool { false }
}

@MainActor
final class SystemFastVoiceAudioEngineAdapter: FastVoiceAudioEngineAdapter {
    private var engine: AVAudioEngine?
    private struct Levels: Sendable {
        var callbacks = 0
        var inputFrames = 0
        var pcmFrames = 0
        var inputPeak: Float = 0
        var pcmPeak: Int = 0
    }
    private var levels: OSAllocatedUnfairLock<Levels>?
    private var inputRate: Double = 0
    var hasSustainedSilence: Bool {
        // Hardware can stop before the configuration notification. The tap still owns its samples.
        guard inputRate > 0, let stats = levels?.withLock({ $0 }) else { return false }
        return stats.callbacks > 1 && Double(stats.inputFrames) >= inputRate && stats.inputPeak == 0
    }
    var configurationChangeSource: AnyObject? { engine }
    private var tapInstalled = false
    /// Voice processing kept the microphone from starting, or gave silence, on this capture.
    private var voiceProcessingFailed = false
    private var usingVoiceProcessing = false
    private let wantsVoiceProcessing: @MainActor () -> Bool

    init(wantsVoiceProcessing: @escaping @MainActor () -> Bool = { VoiceHandsFree.listensOverMusic() }) {
        self.wantsVoiceProcessing = wantsVoiceProcessing
    }

    func dropVoiceProcessing() -> Bool {
        guard usingVoiceProcessing, !voiceProcessingFailed else { return false }
        voiceProcessingFailed = true
        AppLog.shared.add("voice", "fast voice listens without voice processing from now on")
        return true
    }

    func start(sampleRate: Double, onFailure: @escaping @MainActor (Error) -> Void, onPCM: @escaping @MainActor (Data) -> Void) throws {
        stop()
        // The recording session must be active before constructing the input graph.
        let engine = AVAudioEngine()
        self.engine = engine
        let input = engine.inputNode
        // Echo and noise reduction, and Voice Isolation when the owner chose it in Control Center: the
        // owner's voice comes through, music, a video on this iPhone and road noise much less. It is
        // switched on before the format is read, as it changes the input's format.
        var processed = false
        if wantsVoiceProcessing(), !voiceProcessingFailed {
            do {
                if !input.isVoiceProcessingEnabled { try input.setVoiceProcessingEnabled(true) }
                VoiceHandsFree.configureVoiceProcessing(input)
                processed = true
            } catch {
                voiceProcessingFailed = true
                AppLog.shared.add("voice", "fast voice voice processing unavailable code=\((error as NSError).code); listening without it")
            }
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0,
              format.channelCount > 0,
              let pcm = AVAudioFormat(
                commonFormat: .pcmFormatInt16,
                sampleRate: sampleRate,
                channels: 1,
                interleaved: true
              ),
              let converter = AVAudioConverter(from: format, to: pcm) else {
            #if targetEnvironment(simulator)
            engine.prepare()
            try engine.start()
            return
            #else
            if processed {
                // No usable format with voice processing on this route: once more without it.
                AppLog.shared.add("voice", "fast voice voice processing gave no input format; trying without it")
                voiceProcessingFailed = true
                try? input.setVoiceProcessingEnabled(false)
                return try start(sampleRate: sampleRate, onFailure: onFailure, onPCM: onPCM)
            }
            throw VoiceSocketFailure.microphone
            #endif
        }
        usingVoiceProcessing = processed
        AppLog.shared.add("voice", "fast voice tap hardware=\(input.inputFormat(forBus: 0)) input=\(format) pcm=\(pcm) voiceProcessing=\(processed) micMode=\(VoiceHandsFree.microphoneModeName)")
        let tap = makeTap(format: format, pcm: pcm, converter: converter, fail: onFailure, deliver: onPCM)
        input.installTap(onBus: 0, bufferSize: 1024, format: format, block: tap)
        tapInstalled = true
        engine.prepare()
        do {
            try engine.start()
        } catch {
            stop()
            if processed {
                // Voice processing can keep the microphone from starting (some Bluetooth routes): once
                // more without it, so Fast Voice still listens.
                AppLog.shared.add("voice", "fast voice microphone did not start with voice processing code=\((error as NSError).code); trying without it")
                voiceProcessingFailed = true
                try? input.setVoiceProcessingEnabled(false)
                return try start(sampleRate: sampleRate, onFailure: onFailure, onPCM: onPCM)
            }
            throw error
        }
    }

    func stop() {
        defer { levels = nil }
        guard let engine else { return }
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        if engine.isRunning {
            engine.stop()
        }
        self.engine = nil
        if let stats = levels?.withLock({ $0 }) {
            AppLog.shared.add("voice", "fast voice tap callbacks=\(stats.callbacks) inputFrames=\(stats.inputFrames) inputPeak=\(stats.inputPeak) pcmFrames=\(stats.pcmFrames) pcmPeak=\(stats.pcmPeak)")
        }
    }

    nonisolated static func inputPeak(_ buffer: AVAudioPCMBuffer) -> Float {
        let frames = Int(buffer.frameLength)
        let stride = buffer.stride
        func peak<T: BinaryInteger>(_ channels: UnsafePointer<UnsafeMutablePointer<T>>, scale: Float) -> Float {
            var result: Float = 0
            for channel in 0..<Int(buffer.format.channelCount) {
                let samples = channels[channel]
                for i in 0..<frames { result = max(result, abs(Float(samples[i * stride]))) }
            }
            return result / scale
        }
        if let channels = buffer.int16ChannelData { return peak(channels, scale: 32_768) }
        if let channels = buffer.int32ChannelData { return peak(channels, scale: 2_147_483_648) }
        guard let channels = buffer.floatChannelData else { return 0 }
        var result: Float = 0
        for channel in 0..<Int(buffer.format.channelCount) {
            let samples = channels[channel]
            for i in 0..<frames { result = max(result, abs(samples[i * stride])) }
        }
        return result
    }

    func makeTap(
        format: AVAudioFormat,
        pcm: AVAudioFormat,
        converter: AVAudioConverter,
        fail: @escaping @MainActor (Error) -> Void,
        deliver: @escaping @MainActor (Data) -> Void
    ) -> AVAudioNodeTapBlock {
        let levels = OSAllocatedUnfairLock(initialState: Levels())
        self.levels = levels
        inputRate = format.sampleRate
        return Self.tapBlock(format: format, pcm: pcm, converter: converter, levels: levels, fail: fail, deliver: deliver)
    }

    nonisolated private static func tapBlock(
        format: AVAudioFormat,
        pcm: AVAudioFormat,
        converter: AVAudioConverter,
        levels: OSAllocatedUnfairLock<Levels>,
        fail: @escaping @MainActor (Error) -> Void,
        deliver: @escaping @MainActor (Data) -> Void
    ) -> AVAudioNodeTapBlock {
        { buffer, _ in
            let frames = Int(buffer.frameLength)
            let peak = Self.inputPeak(buffer)
            levels.withLock {
                $0.callbacks += 1
                $0.inputFrames += frames
                $0.inputPeak = max($0.inputPeak, peak)
            }
            let count = AVAudioFrameCount(ceil(Double(buffer.frameLength) * pcm.sampleRate / format.sampleRate)) + 32
            guard let converted = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: count) else { return }
            var supplied = false
            var error: NSError?
            let status = converter.convert(to: converted, error: &error) { _, state in
                if supplied {
                    state.pointee = .noDataNow
                    return nil
                }
                supplied = true
                state.pointee = .haveData
                return buffer
            }
            if status == .error {
                let failure = error ?? (VoiceSocketFailure.microphone as NSError)
                Task { @MainActor in fail(failure) }
                return
            }
            guard let samples = converted.int16ChannelData?[0], converted.frameLength > 0 else { return }
            let countPCM = Int(converted.frameLength)
            var peakPCM = 0
            for i in 0..<countPCM { peakPCM = max(peakPCM, abs(Int(samples[i]))) }
            levels.withLock { [peakPCM] stats in
                stats.pcmFrames += countPCM
                stats.pcmPeak = max(stats.pcmPeak, peakPCM)
            }
            let data = Data(bytes: samples, count: countPCM * MemoryLayout<Int16>.size)
            Task { @MainActor in deliver(data) }
        }
    }
}

/// Lightweight 16 kHz Int16 mono PCM capture for Fast Voice.
/// Activates audio only while listening,
/// yields immediately to external media playback, and releases with `.notifyOthersOnDeactivation`.
@MainActor
final class FastVoiceAudio {
    static let sampleRate: Double = 16_000
    private static weak var activeCapture: FastVoiceAudio?

    /// One automatic retry per user request, even when it moves from Siri to the foreground.
    @MainActor
    final class StartupRecovery {
        private(set) var used = false
        private var nextAllowed = ContinuousClock.now

        func beginRequest() { used = false }

        func claim(at now: ContinuousClock.Instant = .now) -> Bool {
            guard !used, now >= nextAllowed else { return false }
            used = true
            nextAllowed = now + .seconds(5)
            return true
        }
    }

    private var recovery = StartupRecovery()
    var hasSustainedSilence: Bool { !hasObservedNonZeroInput && engineAdapter.hasSustainedSilence }

    private let sessionAdapter: FastVoiceAudioSessionAdapter
    private let engineAdapter: FastVoiceAudioEngineAdapter
    private let notificationCenter: NotificationCenter
    private let sleep: @Sendable (Duration) async throws -> Void
    private let isInputMuted: @MainActor () -> Bool
    private let zeroInputWatchEnabled: Bool
    private let foregroundRoute: @MainActor () -> String?
    /// Keep listening when other audio plays (VoiceHandsFree.listensOverMusic) instead of giving the
    /// microphone back.
    private let listensOverMusic: @MainActor () -> Bool
    private var recoveryTask: Task<Void, Never>?
    private var engineObserver: NSObjectProtocol?

    private static func activeRoute() -> String? {
        let session = AVAudioSession.sharedInstance()
        let route = session.currentRoute
        guard UIApplication.shared.applicationState == .active, session.category == .playAndRecord,
              session.inputNumberOfChannels > 0, session.sampleRate > 0, !route.inputs.isEmpty else { return nil }
        // Port identifiers are for local equality only and must never enter logs.
        return (route.inputs + route.outputs).map(\.uid).joined(separator: "|")
            + ":\(session.sampleRate):\(session.inputNumberOfChannels)"
    }

    private var policy = VoiceAudioSessionPolicy()
    private var backgroundGrant: BackgroundRecordingGrant?
    private var observers: [NSObjectProtocol] = []
    private var pcmHandler: (@MainActor (Data) -> Void)?
    private var failureHandler: (@MainActor (Error) -> Void)?
    private var liveInputWaiters: [UUID: AsyncStream<LiveInputWaitResult>.Continuation] = [:]
    private var generation: UInt64 = 0
    private var recentConfigRestarts: [TimeInterval] = []
    private static let maxConfigRestartsInWindow = 3
    private static let configRestartWindowSeconds: TimeInterval = 2.0

    enum AudioLifecycleEvent: Equatable, Sendable {
        case interruptionBegan(reason: String, sessionState: VoiceAudioSessionPolicy.SessionAudioState)
        case secondaryAudioSilencedBegan(sessionState: VoiceAudioSessionPolicy.SessionAudioState)
        case engineConfigurationChanged(restarted: Bool, sessionState: VoiceAudioSessionPolicy.SessionAudioState)
    }

    private(set) var isRunning = false
    private(set) var hasObservedNonZeroInput = false
    private(set) var failureSnapshot: VoiceAudioSessionSnapshot?
    var onExternalMediaInterruption: (@MainActor () -> Void)?
    var onAudioLifecycleEvent: (@MainActor (AudioLifecycleEvent) -> Void)?

    init(
        sessionAdapter: FastVoiceAudioSessionAdapter? = nil,
        engineAdapter: FastVoiceAudioEngineAdapter? = nil,
        notificationCenter: NotificationCenter = .default,
        zeroInputWatchEnabled: Bool? = nil,
        foregroundRoute: (@MainActor () -> String?)? = nil,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        isInputMuted: @escaping @MainActor () -> Bool = { AVAudioApplication.shared.isInputMuted },
        listensOverMusic: (@MainActor () -> Bool)? = nil
    ) {
        // A test's own audio session keeps the yielding it checks unless it asks otherwise.
        let injectedSession = sessionAdapter != nil
        let fallback: @MainActor () -> Bool
        if injectedSession { fallback = { false } } else { fallback = { VoiceHandsFree.listensOverMusic() } }
        self.listensOverMusic = listensOverMusic ?? fallback
        self.sessionAdapter = sessionAdapter ?? SystemFastVoiceAudioSessionAdapter()
        self.engineAdapter = engineAdapter ?? SystemFastVoiceAudioEngineAdapter()
        self.notificationCenter = notificationCenter
        #if targetEnvironment(simulator)
        self.zeroInputWatchEnabled = zeroInputWatchEnabled ?? false
        #else
        self.zeroInputWatchEnabled = zeroInputWatchEnabled ?? true
        #endif
        self.foregroundRoute = foregroundRoute ?? { FastVoiceAudio.activeRoute() }
        self.sleep = sleep
        self.isInputMuted = isInputMuted
    }

    deinit {
        recoveryTask?.cancel()
        if let engineObserver { notificationCenter.removeObserver(engineObserver) }
        for observer in observers {
            notificationCenter.removeObserver(observer)
        }
        for waiter in liveInputWaiters.values {
            waiter.yield(.stopped)
            waiter.finish()
        }
    }

    func requestRecordingAccess() async -> Bool {
        await sessionAdapter.requestRecordingAccess()
    }

    func setBackgroundRecordingGrant(_ grant: BackgroundRecordingGrant?) {
        backgroundGrant = grant
    }

    func clearBackgroundRecordingGrant(token: UUID) {
        guard backgroundGrant?.token == token else { return }
        backgroundGrant = nil
    }

    func start(
        recovery: StartupRecovery? = nil,
        onPCM: @escaping @MainActor (Data) -> Void,
        onFailure: (@MainActor (Error) -> Void)? = nil
    ) throws {
        if let prior = Self.activeCapture, prior !== self { prior.stop() }
        stop()
        if let recovery { self.recovery = recovery }
        else { self.recovery.beginRequest() }
        policy.reset()
        hasObservedNonZeroInput = false
        failureSnapshot = nil
        pcmHandler = onPCM
        failureHandler = onFailure

        var configured = false
        do {
            if backgroundGrant != nil {
                try sessionAdapter.configureForBackgroundCapture()
            } else {
                try sessionAdapter.configureForCapture()
            }
            configured = true
            try startEngine()
        } catch {
            failureSnapshot = .current()
            pcmHandler = nil
            failureHandler = nil
            if configured { sessionAdapter.deactivateNotifyingOthers() }
            throw error
        }

        isRunning = true
        Self.activeCapture = self
        installObservers()
        scheduleSilentInputRecovery()
    }

    private var expectedRecoveryRoute: String?

    /// The engine may be rebuilt: never after giving the microphone back, and, unless listening over
    /// music, not while other audio plays.
    private func mayRestartEngine(_ state: VoiceAudioSessionPolicy.SessionAudioState) -> Bool {
        if listensOverMusic() { return !policy.yieldedToExternalMedia }
        return policy.shouldAllowEngineConfigurationRestart(sessionState: state)
    }

    private func scheduleSilentInputRecovery() {
        guard zeroInputWatchEnabled, !isInputMuted(), let route = foregroundRoute(),
              mayRestartEngine(sessionAdapter.currentSessionState()) else { return }
        expectedRecoveryRoute = route
        let expected = generation
        for name in [UIApplication.willResignActiveNotification, AVAudioSession.routeChangeNotification] {
            observers.append(notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, self.generation == expected else { return }
                    if note.name == UIApplication.willResignActiveNotification {
                        self.recoveryTask?.cancel()
                        return
                    }
                    let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
                        .flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
                    let current = self.foregroundRoute()
                    // Keep silent-input recovery armed across our own categoryChange settle (for example
                    // when switching from Standard Voice's .voiceChat 24kHz to Fast Voice's .default 48kHz).
                    if reason == .categoryChange {
                        if let current { self.expectedRecoveryRoute = current }
                    } else if current != self.expectedRecoveryRoute {
                        self.recoveryTask?.cancel()
                    }
                }
            })
        }
        recoveryTask = Task { @MainActor [weak self, sleep, backgroundGrant] in
            do { try await sleep(.milliseconds(1500)) } catch { return }
            guard let self, !Task.isCancelled, self.isRunning, self.generation == expected,
                  !self.hasObservedNonZeroInput, !self.isInputMuted(),
                  let currentRoute = self.foregroundRoute(), currentRoute == self.expectedRecoveryRoute,
                  self.mayRestartEngine(self.sessionAdapter.currentSessionState())
            else { return }
            if self.hasSustainedSilence {
                // Voice processing can give pure silence on some routes: once more without it before
                // giving up on the microphone.
                guard self.engineAdapter.dropVoiceProcessing() else {
                    AppLog.shared.add("voice", "fast voice stopped after sustained zero input")
                    self.failCapture(VoiceSocketFailure.microphone)
                    return
                }
                AppLog.shared.add("voice", "fast voice zero input with voice processing, rebuilding capture without it")
                do { try self.startEngine() } catch { self.failCapture(error) }
                return
            }
            // A foreground route can appear during Siri handoff. Reserve the retry for VoiceModel.
            guard backgroundGrant == nil, self.recovery.claim() else { return }
            AppLog.shared.add("voice", "fast voice zero input after 1.5s, rebuilding capture once")
            do { try self.startEngine() } catch { self.failCapture(error) }
        }
    }

    func stop() {
        if Self.activeCapture === self { Self.activeCapture = nil }
        recoveryTask?.cancel()
        recoveryTask = nil
        let wasRunning = isRunning
        isRunning = false
        generation &+= 1
        recentConfigRestarts.removeAll()
        pcmHandler = nil
        failureHandler = nil
        removeObservers()
        engineAdapter.stop()
        if wasRunning {
            sessionAdapter.deactivateNotifyingOthers()
        }
        finishAllLiveInputWaiters(with: .stopped)
    }

    func waitForLiveInput(
        timeout: Duration = OpeningVoiceAudio.defaultLiveInputWaitTimeout
    ) async -> LiveInputWaitResult {
        if Task.isCancelled { return .cancelled }
        if !zeroInputWatchEnabled { return .skippedDisabled }
        if isInputMuted() { return .skippedMuted }
        if hasObservedNonZeroInput { return .live }
        if !isRunning { return .stopped }

        let waiterID = UUID()
        let (stream, continuation) = AsyncStream<LiveInputWaitResult>.makeStream()
        liveInputWaiters[waiterID] = continuation

        let timeoutTask = Task { @MainActor [weak self, sleep] in
            do {
                try await sleep(timeout)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.finishLiveInputWaiter(id: waiterID, result: .timedOut)
        }
        defer {
            timeoutTask.cancel()
            finishLiveInputWaiter(id: waiterID, result: .cancelled)
        }

        return await withTaskCancellationHandler {
            var outcome: LiveInputWaitResult = .cancelled
            for await value in stream {
                outcome = value
                break
            }
            return outcome
        } onCancel: { [weak self] in
            Task { @MainActor [weak self] in
                self?.finishLiveInputWaiter(id: waiterID, result: .cancelled)
            }
        }
    }

    private func deliverPCM(_ data: Data, generation expectedGeneration: UInt64) {
        guard isRunning, generation == expectedGeneration, !data.isEmpty else { return }
        if !hasObservedNonZeroInput, Self.containsNonZeroPCM16(data) {
            hasObservedNonZeroInput = true
            recoveryTask?.cancel()
            AppLog.shared.add("voice", "fast voice first nonzero PCM \(VoiceAudioSessionSnapshot.current().summary)")
            finishAllLiveInputWaiters(with: .live)
        }
        pcmHandler?(data)
    }

    private static func containsNonZeroPCM16(_ data: Data) -> Bool {
        let sampleCount = data.count / MemoryLayout<Int16>.size
        guard sampleCount > 0 else { return false }
        return data.withUnsafeBytes { bytes in
            for i in 0..<sampleCount {
                let lo = UInt16(bytes[i * 2])
                let hi = UInt16(bytes[i * 2 + 1]) << 8
                if (lo | hi) != 0 { return true }
            }
            return false
        }
    }

    private func installObservers() {
        observers.append(
            notificationCenter.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                let type = VoiceAudioSessionPolicy.interruptionType(from: note.userInfo)
                let rawReason = note.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt
                let reason = rawReason.flatMap(AVAudioSession.InterruptionReason.init(rawValue:))
                Task { @MainActor [weak self] in
                    self?.handleInterruption(type: type, reason: reason)
                }
            }
        )
        observers.append(
            notificationCenter.addObserver(
                forName: AVAudioSession.silenceSecondaryAudioHintNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                let hint = VoiceAudioSessionPolicy.secondaryAudioHintType(from: note.userInfo)
                Task { @MainActor [weak self] in
                    self?.handleSecondaryAudioHint(hint)
                }
            }
        )
        observers.append(
            notificationCenter.addObserver(
                forName: AVAudioApplication.inputMuteStateChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.isInputMuted() {
                        self.finishAllLiveInputWaiters(with: .skippedMuted)
                    }
                }
            }
        )
        observers.append(
            notificationCenter.addObserver(
                forName: AVAudioSession.routeChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                Task { @MainActor [weak self] in
                    guard self?.isRunning == true else { return }
                    VoiceAudioSessionLog.logRouteChange(source: "fast voice", notification: note)
                }
            }
        )
    }

    private func removeObservers() {
        if let engineObserver { notificationCenter.removeObserver(engineObserver) }
        engineObserver = nil
        for observer in observers {
            notificationCenter.removeObserver(observer)
        }
        observers.removeAll()
    }

    private func handleInterruption(
        type: AVAudioSession.InterruptionType?,
        reason: AVAudioSession.InterruptionReason?
    ) {
        guard isRunning, let type else { return }
        switch type {
        case .began:
            guard VoiceAudioInterruptionPolicy.onBegan(reason: reason) == .releaseAudioSession else { return }
            let state = sessionAdapter.currentSessionState()
            let reasonName = VoiceAudioSessionSnapshot.interruptionReasonName(reason)
            _ = policy.handleInterruptionBegan(sessionState: state)
            let notifyEvent = onAudioLifecycleEvent
            let notifyLegacy = onExternalMediaInterruption
            stop()
            notifyEvent?(.interruptionBegan(reason: reasonName, sessionState: state))
            notifyLegacy?()
        case .ended:
            break
        @unknown default:
            break
        }
    }

    private func handleSecondaryAudioHint(_ hint: AVAudioSession.SilenceSecondaryAudioHintType?) {
        guard isRunning, let hint else { return }
        if listensOverMusic() {
            // Music started (or stopped) in another app: keep listening over it.
            AppLog.shared.add("voice", "fast voice keeps listening over other audio (hint=\(hint == .begin ? "begin" : "end"))")
            return
        }
        if policy.handleSecondaryAudioHint(type: hint) == .releaseSession {
            let state = sessionAdapter.currentSessionState()
            let notifyEvent = onAudioLifecycleEvent
            let notifyLegacy = onExternalMediaInterruption
            stop()
            notifyEvent?(.secondaryAudioSilencedBegan(sessionState: state))
            notifyLegacy?()
        }
    }

    private func startEngine() throws {
        generation &+= 1
        let activeGeneration = generation
        if let engineObserver { notificationCenter.removeObserver(engineObserver) }
        engineObserver = nil
        try engineAdapter.start(sampleRate: Self.sampleRate, onFailure: { [weak self] error in
            guard let self, self.isRunning, self.generation == activeGeneration else { return }
            self.failCapture(error)
        }) { [weak self] data in
            self?.deliverPCM(data, generation: activeGeneration)
        }
        engineObserver = notificationCenter.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engineAdapter.configurationChangeSource, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == activeGeneration else { return }
                self.handleConfigurationChange()
            }
        }
    }

    private func failCapture(_ error: Error) {
        failureSnapshot = .current()
        let failure = failureHandler
        stop()
        failure?(error)
    }

    private func handleConfigurationChange() {
        guard isRunning else { return }
        let state = sessionAdapter.currentSessionState()
        guard mayRestartEngine(state) else {
            let notifyEvent = onAudioLifecycleEvent
            let notifyLegacy = onExternalMediaInterruption
            stop()
            notifyEvent?(.engineConfigurationChanged(restarted: false, sessionState: state))
            notifyLegacy?()
            return
        }
        guard pcmHandler != nil else { return }
        if !hasObservedNonZeroInput, hasSustainedSilence || !recovery.claim() {
            AppLog.shared.add("voice", "fast voice stopped before first input after configuration change")
            failCapture(VoiceSocketFailure.microphone)
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        recentConfigRestarts.removeAll { now - $0 > Self.configRestartWindowSeconds }
        if recentConfigRestarts.count >= Self.maxConfigRestartsInWindow {
            AppLog.shared.add("voice", "fast voice configuration change storm detected (\(recentConfigRestarts.count) restarts in \(Int(Self.configRestartWindowSeconds))s); stopping capture")
            let fallback = failureHandler == nil ? onAudioLifecycleEvent : nil
            failCapture(VoiceSocketFailure.microphone)
            fallback?(.engineConfigurationChanged(restarted: false, sessionState: state))
            return
        }
        recentConfigRestarts.append(now)
        do {
            try startEngine()
            onAudioLifecycleEvent?(.engineConfigurationChanged(restarted: true, sessionState: state))
        } catch {
            let fallback = failureHandler == nil ? onAudioLifecycleEvent : nil
            failCapture(error)
            fallback?(.engineConfigurationChanged(restarted: false, sessionState: state))
        }
    }

    private func finishLiveInputWaiter(id: UUID, result: LiveInputWaitResult) {
        guard let continuation = liveInputWaiters.removeValue(forKey: id) else { return }
        continuation.yield(result)
        continuation.finish()
    }

    private func finishAllLiveInputWaiters(with result: LiveInputWaitResult) {
        let waiters = Array(liveInputWaiters.values)
        liveInputWaiters.removeAll()
        for waiter in waiters {
            waiter.yield(result)
            waiter.finish()
        }
    }
}
