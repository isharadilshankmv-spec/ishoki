import CryptoKit
import Foundation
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
