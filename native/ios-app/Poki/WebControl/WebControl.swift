import AVFoundation
import CryptoKit
import Foundation
import Speech
import UIKit
import Observation
import Security

/// Web Control: this iPhone signs in to the owner's Agent Controller relay (the same account their Macs
/// use) and takes tasks sent from its web page. Each task runs as a hand-off, like `ask_poki`, with the
/// model chosen in Poki's settings; its steps and result go back to the page. The token lives in the
/// keychain; the password is sent once to sign in and never stored.
@MainActor
@Observable
final class WebControl {
    static let shared = WebControl()

    struct Saved: Codable, Equatable {
        var url: String
        var token: String
        var account: String
        var deviceName: String
        /// SHA-256 of the relay's own certificate (its home-network listener), pinned at sign-in after the
        /// owner compared its code with the web page. nil for a relay with a publicly trusted certificate.
        var pin: String?
    }

    /// The relay's certificate was not publicly trusted: the owner checks `code` against the web page.
    struct NeedsTrust: Error {
        let fingerprint: String
        var code: String { PinCheck.code(fingerprint) }
    }

    enum State: Equatable {
        case signedOut
        case connecting
        case waiting
        case working(String)
        case problem(String)
    }

    private(set) var saved: Saved?
    private(set) var state: State = .signedOut
    private(set) var lastResult: String?

    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private let pinCheck: PinCheck
    @ObservationIgnored private let session: URLSession

    private static let keychainAccount = "web-control"

    private init() {
        let check = PinCheck()
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 45
        c.waitsForConnectivity = false
        pinCheck = check
        session = URLSession(configuration: c, delegate: check, delegateQueue: nil)
    }

    func install(app: AppModel) {
        self.app = app
        if let data = try? Keychain.read(Self.keychainAccount), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            self.saved = saved
            pinCheck.pin = saved.pin
            start()
        }
    }

    // MARK: Signing in and out

    struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    static func normalized(_ text: String) -> URL? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while t.hasSuffix("/") { t.removeLast() }
        guard let url = URL(string: t), url.scheme?.lowercased() == "https", url.host() != nil else { return nil }
        return url
    }

    /// Signs in. When the relay's certificate is its own (not publicly trusted), the first try throws
    /// `NeedsTrust`; after the owner confirms the code, call again with `trusting` set to its fingerprint.
    func signIn(url text: String, username: String, password: String, deviceName: String, trusting pin: String? = nil) async throws {
        guard let url = Self.normalized(text) else { throw Problem("Enter the relay's https:// address.") }
        let name = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Problem("Give this iPhone a name.") }
        let body: [String: Any] = ["username": username, "password": password, "kind": "device", "device_name": name]
        pinCheck.pin = pin
        pinCheck.clearSeen()
        let reply: (Int, [String: Any]?)
        do {
            reply = try await call("POST", url.absoluteString + "/api/login", token: nil, body: body)
        } catch {
            pinCheck.pin = nil
            if pin == nil, let seen = pinCheck.lastUntrusted { throw NeedsTrust(fingerprint: seen) }
            if pin != nil, (error as? URLError)?.code == .cancelled {
                throw Problem("The relay’s certificate changed since you checked its code. Start again.")
            }
            throw error
        }
        let (status, json) = reply
        guard status == 200, let token = json?["token"] as? String else {
            pinCheck.pin = nil
            throw Problem(json?["error"] as? String ?? "The relay answered HTTP \(status).")
        }
        let saved = Saved(url: url.absoluteString, token: token, account: json?["account"] as? String ?? username, deviceName: name, pin: pin)
        try Keychain.write(JSONEncoder().encode(saved), account: Self.keychainAccount)
        self.saved = saved
        AppLog.shared.add("web", "signed in to Web Control as \(name)")
        start()
    }

    func signOut() async {
        let old = saved
        forget()
        if let old {
            // The pin is kept for this one call so the relay can drop this iPhone's token too.
            pinCheck.pin = old.pin
            _ = try? await call("POST", old.url + "/api/logout", token: old.token, body: nil)
            if saved == nil { pinCheck.pin = nil }
        }
    }

    private func forget() {
        pinCheck.pin = nil
        loop?.cancel()
        loop = nil
        saved = nil
        state = .signedOut
        Keychain.delete(Self.keychainAccount)
        app?.background.releaseWebControl()
    }

    // MARK: Waiting for tasks

    private func start() {
        loop?.cancel()
        state = .connecting
        // Signed in: the app stays up in the background to take tasks, with the session on or off.
        app?.background.holdForWebControl()
        loop = Task { [weak self] in await self?.run() }
    }

    private func run() async {
        while !Task.isCancelled, let saved {
            if state == .signedOut { state = .connecting }
            // Each turn of the wait (about every 25 seconds) looks after what keeps the app running.
            app?.background.ensure("web control")
            do {
                let (status, json) = try await call("GET", saved.url + "/api/device/poll", token: saved.token, body: nil)
                switch status {
                case 200:
                    if let json, let id = json["id"] as? String, let task = json["task"] as? String {
                        await handle(id: id, task: task, saved: saved)
                    } else {
                        state = .problem("The relay sent a task this version can’t read.")
                        try? await Task.sleep(for: .seconds(10))
                    }
                case 204:
                    state = .waiting
                    // The relay holds each poll open for about 25 seconds; this only guards against one that does not.
                    try? await Task.sleep(for: .seconds(1))
                case 401:
                    AppLog.shared.add("web", "Web Control token no longer valid; signed out")
                    forget()
                    state = .problem("This iPhone was signed out. Sign in again.")
                    return
                default:
                    state = .problem(json?["error"] as? String ?? "The relay answered HTTP \(status).")
                    try? await Task.sleep(for: .seconds(10))
                }
            } catch is CancellationError {
                return
            } catch {
                if Task.isCancelled { return }
                if saved.pin != nil, (error as? URLError)?.code == .cancelled {
                    state = .problem("The relay’s certificate is not the one you checked. Sign out, then sign in again and compare the code.")
                } else {
                    state = .problem("Can’t reach the relay. Check that the Mac is on, and that this iPhone reaches it over Tailscale or the same Wi-Fi.")
                }
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    @discardableResult
    private func report(_ id: String, _ saved: Saved, _ event: [String: Any]) async -> Bool {
        let result = try? await call("POST", saved.url + "/api/tasks/\(id)/events", token: saved.token, body: event)
        return result?.1?["stop"] as? Bool ?? false
    }

    private func handle(id: String, task: String, saved: Saved) async {
        // The owner's own diagnostics request from the relay (never a bot's task): the voice settings and
        // the recent log come back as the task's events, so a voice problem can be seen without the phone
        // in hand. Nothing is run and nothing is changed. The log holds no keys or typed text (AppLog).
        // The owner's native control tests: "ishoki:native-test" (probe, screenshot, Home, screenshot)
        // and "ishoki:native {json}" (one request). Never a bot's task.
        let trimmedTask = task.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ScreenControl.isBotTask(task), trimmedTask == "ishoki:native-test" || trimmedTask.hasPrefix("ishoki:native ") {
            let answer: String
            if trimmedTask == "ishoki:native-test" {
                answer = (await NativeControl.selfTest(app: app)).joined(separator: "\n")
            } else {
                answer = await NativeControl.ownerRequest(String(trimmedTask.dropFirst("ishoki:native ".count)), app: app)
            }
            await report(id, saved, ["type": "status", "status": answer.contains("FAIL") ? "failed" : "done", "text": String(answer.prefix(3900))])
            return
        }
        let ownerDiagnostics = trimmedTask == Self.diagnosticsTask && !ScreenControl.isBotTask(task)
        if ownerDiagnostics || Self.isBotDoctor(task) {
            AppLog.shared.add("web", ownerDiagnostics ? "diagnostics sent to Web Control" : "doctor answered for a bot")
            let parts = Self.diagnosticsParts(app: app, includeLog: ownerDiagnostics)
            for part in parts.dropFirst() {
                await report(id, saved, ["type": "log", "text": part])
            }
            await report(id, saved, ["type": "status", "status": "done", "text": parts.first ?? "Diagnostics sent."])
            return
        }
        guard let app else {
            await report(id, saved, ["type": "status", "status": "failed", "text": "Ishoki was not ready on \(saved.deviceName)."])
            return
        }
        // Headless for Ish Bots: a bot's task (the ishoki connector marks it) never needs the screen, so
        // rather than being turned away it waits (up to three minutes) for the task under way. The owner's
        // own task from the page may use the screen.
        let headless = ScreenControl.botsHeadless && ScreenControl.isBotTask(task)
        if Self.busy {
            guard headless else {
                await report(id, saved, ["type": "status", "status": "failed", "text": "\(saved.deviceName) is busy with another task. Try again when it is done."])
                return
            }
            await report(id, saved, ["type": "status", "status": "running", "text": "Waiting for the task under way on \(saved.deviceName)."])
            var waited = 0
            while Self.busy, waited < 180, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                waited += 2
                // A ping keeps the task alive on the relay, and Stop on the page is heard while it waits.
                if await report(id, saved, ["type": "ping"]) {
                    await report(id, saved, ["type": "status", "status": "stopped", "text": "Stopped before it started on \(saved.deviceName)."])
                    return
                }
            }
            if Task.isCancelled { return }
            if Self.busy {
                await report(id, saved, ["type": "status", "status": "failed", "text": "\(saved.deviceName) was still busy after 3 minutes. Try again later."])
                return
            }
        }
        if headless { ScreenControl.beginHeadlessTask() }
        defer { if headless { ScreenControl.endHeadlessTask() } }
        // Claim the phone now, before the network report: a message the owner sends meanwhile must wait
        // for this task (or see it busy), never run headless beside it as if it were the bot's.
        guard ChatModel.reserveDelegated(requester: "Web Control") else {
            await report(id, saved, ["type": "status", "status": "failed", "text": "\(saved.deviceName) is busy with another task. Try again when it is done."])
            return
        }
        defer { ChatModel.releaseDelegated() }
        state = .working(task)
        AppLog.shared.add("web", "task from Web Control (\(task.count) characters)\(headless ? ", headless" : "")")
        await report(id, saved, ["type": "status", "status": "running", "text": "Started on \(saved.deviceName) with \(ModelKeys.selectedProvider.rawValue)\(headless ? ", headless (no screen)" : "")."])

        let chat = ChatModel(app: app, kind: .handoff, requester: "Web Control", sessionID: SessionStore.shared.handoffID(for: nil))
        let job = Task { @MainActor in await chat.runDelegated(task, reserved: true) }

        // Forward finished plan steps while the task runs, and pass on Stop from the page.
        let progress = StepWatch()
        let watcher = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                var lines: [String] = []
                for entry in chat.entries {
                    guard case .plan(let steps) = entry.kind else { continue }
                    for step in steps where step.state == .done || step.state == .failed {
                        if progress.sent.insert(step.id).inserted { lines.append((step.state == .failed ? "✗ " : "✓ ") + step.text) }
                    }
                }
                let event: [String: Any] = lines.isEmpty ? ["type": "ping"] : ["type": "step", "text": lines.joined(separator: "\n")]
                if await self.report(id, saved, event), !progress.stopping {
                    progress.stopping = true
                    job.cancel()
                }
            }
        }

        let result = await job.value
        watcher.cancel()
        let status = progress.stopping ? "stopped" : (result.success == false ? "failed" : "done")
        lastResult = result.text
        await report(id, saved, ["type": "status", "status": status, "text": result.text])
        state = .waiting
    }

    /// Ishoki is on a task already (the owner's chat, an agent's hand-off or an outside agent's session).
    private static var busy: Bool {
        AskPoki.chat?.running == true || ChatModel.delegatedBusy != nil || AskPoki.liveSessionID != nil
    }

    /// What the step watcher has sent so far, and whether the page asked to stop.
    @MainActor
    private final class StepWatch {
        var sent = Set<UUID>()
        var stopping = false
    }

    // MARK: HTTP

    private func call(_ method: String, _ address: String, token: String?, body: [String: Any]?) async throws -> (Int, [String: Any]?) {
        guard let url = URL(string: address) else { throw Problem("Bad relay address.") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = data.isEmpty ? nil : (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return (status, json)
    }
}

/// Checks the relay's certificate. A publicly trusted certificate (a Tailscale or Cloudflare address)
/// passes as usual. The relay's own home-network certificate passes only when it matches the fingerprint
/// pinned at sign-in, after the owner compared its code with the one on the relay's web page.
final class PinCheck: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var pinned: String?
    private var seen: String?

    var pin: String? {
        get { lock.withLock { pinned } }
        set { lock.withLock { pinned = newValue } }
    }

    /// The fingerprint of the last certificate refused for not being publicly trusted.
    var lastUntrusted: String? { lock.withLock { seen } }

    func clearSeen() { lock.withLock { seen = nil } }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            return (.performDefaultHandling, nil)
        }
        let fingerprint = Self.fingerprint(trust)
        if let pin {
            guard let fingerprint, fingerprint == pin else { return (.cancelAuthenticationChallenge, nil) }
            return (.useCredential, URLCredential(trust: trust))
        }
        if SecTrustEvaluateWithError(trust, nil) { return (.performDefaultHandling, nil) }
        lock.withLock { seen = fingerprint }
        return (.cancelAuthenticationChallenge, nil)
    }

    static func fingerprint(_ trust: SecTrust) -> String? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else { return nil }
        let der = SecCertificateCopyData(leaf) as Data
        return SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }

    /// The first 16 hex digits in four groups, as the relay's web page shows them.
    static func code(_ fingerprint: String) -> String {
        let top = Array(fingerprint.prefix(16).uppercased())
        return stride(from: 0, to: top.count, by: 4).map { String(top[$0..<min($0 + 4, top.count)]) }.joined(separator: " ")
    }
}

// MARK: - Doctor (Web Control task "ishoki:diagnostics" from the owner, "ishoki:doctor" from a bot)

extension WebControl {
    static let diagnosticsTask = "ishoki:diagnostics"
    static let doctorTask = "ishoki:doctor"

    /// A bot's doctor request: the connector's task whose last line is exactly "ishoki:doctor".
    static func isBotDoctor(_ task: String) -> Bool {
        ScreenControl.isBotTask(task)
            && task.split(separator: "\n").last.map { $0.trimmingCharacters(in: .whitespaces) } == doctorTask
    }

    /// Every layer checked, with one fix per problem, then (for the owner only) the recent log, cut into
    /// the relay's 4000-character events. No keys, no typed text (AppLog strips it), nothing changed.
    static func diagnosticsParts(app: AppModel?, includeLog: Bool) -> [String] {
        let info = Bundle.main.infoDictionary ?? [:]
        func yes(_ on: Bool) -> String { on ? "yes" : "no" }
        var fixes: [String] = []
        let account: String
        switch VoiceDirect.account {
        case .openai: account = "openai"
        case .gemini: account = "gemini"
        case .custom: account = "custom endpoint"
        case nil: account = "none"
        }
        let micState = AVAudioApplication.shared.recordPermission
        let mic: String
        switch micState {
        case .granted: mic = "granted"
        case .denied: mic = "denied"; fixes.append("Microphone is off for Ishoki: iPhone Settings > Privacy & Security > Microphone > Ishoki on.")
        case .undetermined: mic = "not asked yet"; fixes.append("Ishoki has not asked for the microphone yet: tap Talk once and allow it.")
        @unknown default: mic = "unknown"
        }
        let speechState = SFSpeechRecognizer.authorizationStatus()
        let speech: String
        switch speechState {
        case .authorized: speech = "authorized"
        case .denied: speech = "denied"; fixes.append("Speech recognition is off for Ishoki: iPhone Settings > Privacy & Security > Speech Recognition > Ishoki on.")
        case .restricted: speech = "restricted"; fixes.append("Speech recognition is restricted (Screen Time or a profile): allow it in Settings > Screen Time.")
        case .notDetermined: speech = "not asked yet"; fixes.append("Ishoki has not asked for speech recognition yet: tap Talk once and allow it.")
        @unknown default: speech = "unknown"
        }
        UIDevice.current.isBatteryMonitoringEnabled = true
        let battery = UIDevice.current.batteryLevel
        let recognizer = SFSpeechRecognizer(locale: .current) ?? SFSpeechRecognizer()
        if recognizer == nil || recognizer?.isAvailable == false {
            fixes.append("Speech recognition is not available: turn on Settings > Siri > Siri & Dictation (or Settings > General > Keyboard > Enable Dictation).")
        } else if recognizer?.supportsOnDeviceRecognition == false {
            fixes.append("On-device speech for \(recognizer?.locale.identifier ?? "this language") is not downloaded: Settings > General > Keyboard > Enable Dictation, then pick Dictation Languages.")
        }
        let usableKey = ModelKeys.hasUsableKey()
        if !usableKey { fixes.append("No model account works: Ishoki > Settings > Models, sign in to Ish Bots again.") }
        if !ScreenControl.ownerAllowed { fixes.append("Headless Mode is on, so Fast Voice cannot run and Talk only dictates: Ishoki > Settings > Headless Mode off.") }
        if VoiceDirect.account == nil, !FastVoiceSettings.isEnabled {
            fixes.append("No live voice account: Talk uses Fast Voice (listens on the iPhone, works through the chat model).")
        }
        if ProcessInfo.processInfo.isLowPowerModeEnabled { fixes.append("Low Power Mode is on: iOS may stop Ishoki in the background. Charge the phone or turn it off.") }
        if battery >= 0, battery < 0.15 { fixes.append("Battery is at \(Int(battery * 100))%: charge the phone.") }
        var lines = [
            "Ishoki \(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?")), iOS \(UIDevice.current.systemVersion)",
            "chat model: \(ModelKeys.selectedProvider.rawValue) / \(ModelKeys.selectedModel); usable key: \(yes(usableKey))",
            "keys on phone: openai \(yes(ModelKeys.hasKey(.openai, storage: .live))), gemini \(yes(ModelKeys.hasKey(.gemini, storage: .live))), chatgpt sign-in \(yes(ChatGPTAccount.isSignedIn(storage: .live)))",
            "fast voice: \(yes(FastVoiceSettings.isEnabled)); transcription chosen: \(FastVoiceTranscriptionStore.selectedProvider().rawValue); resolves to: \(String(describing: FastVoiceTranscriptionStore.resolveProvider()))",
            "live voice account: \(account); route preference: \(VoiceDirect.routePreference().rawValue); can dictate: \(yes(VoiceDirect.canDictate()))",
            "headless mode: \(yes(!ScreenControl.ownerAllowed)); headless for bots: \(yes(ScreenControl.botsHeadless))",
            "microphone: \(mic); speech recognition: \(speech); recognizer \(recognizer?.locale.identifier ?? "none") available \(yes(recognizer?.isAvailable == true)), on-device \(yes(recognizer?.supportsOnDeviceRecognition == true))",
            "low power: \(yes(ProcessInfo.processInfo.isLowPowerModeEnabled)); battery \(battery < 0 ? "unknown" : "\(Int(battery * 100))%")",
        ]
        if let app {
            let r = app.runner
            lines.append("automation: \(app.automationPath == .inProcess ? "in-process" : "runner"); switched on: \(yes(app.sessionOn)); runner paused: \(yes(app.runnerPaused)); stopped by owner: \(yes(app.ownerPaused))")
            lines.append("runner: \(r.state)\(r.detail.map { " (\($0))" } ?? "")\(r.code.map { " code \($0)" } ?? "")")
            if let fix = r.fix, !fix.isEmpty { fixes.append("Automation: \(fix)") }
            if let problem = app.problem, !problem.isEmpty { fixes.append("Ishoki says: \(problem)") }
            if !app.sessionOn { fixes.append("Ishoki is switched off, so nothing can tap or type: open Ishoki and turn it on.") }
        } else {
            fixes.append("Ishoki was not ready (still starting).")
        }
        lines.append(fixes.isEmpty ? "fixes: none needed" : "fixes:\n- " + fixes.joined(separator: "\n- "))
        let summary = lines.joined(separator: "\n")
        var parts = [String(summary.prefix(3900))]
        guard includeLog else { return parts }
        var chunk = ""
        for line in AppLog.shared.lines.suffix(400) {
            let cut = String(line.prefix(600))
            if chunk.count + cut.count + 1 > 3900 {
                parts.append(chunk)
                chunk = ""
            }
            chunk += (chunk.isEmpty ? "" : "\n") + cut
        }
        if !chunk.isEmpty { parts.append(chunk) }
        return parts
    }
}
