import Foundation
import XCTest
@testable import PokiCore

/// The phone as Poki's own process reaches it (LocalRunner's `serve`, standing in for PKInProcess).
/// testmanagerd takes one request at a time: in the system log of ESP-464, a snapshot of a chat app
/// that did not answer for 38 s held testmanagerd for 37 s, and no other request of Poki's (a front-app
/// lookup, a screenshot) was taken until it was through. An app that does not answer holds every
/// request that asks it, and with it everything behind.
final class Phone: @unchecked Sendable {
    private let daemon = NSLock()
    /// The app in front answers again at this time (`now()`); nil: it answers at once.
    let silentUntil = LockedBox<Double?>(nil)
    /// When set, a touch action blocks until this time (`now()`) to simulate a held non-read request.
    let holdActionUntil = LockedBox<Double?>(nil)
    /// Optional delay on escape actions (seconds) to simulate a wedged SpringBoard/FrontBoard.
    let escapeDelay = LockedBox<Double>(0)
    /// When each touch reached the screen.
    let touches = LockedBox<[Double]>([])
    /// Escape actions that reached the phone ("home", "launch:<bundle>", "activate:<bundle>").
    let escapes = LockedBox<[String]>([])

    /// One request through testmanagerd. `asksTheApp`: it waits for the app in front to answer.
    private func daemon<T>(asksTheApp: Bool, _ work: () -> T) -> T {
        daemon.lock(); defer { daemon.unlock() }
        if asksTheApp, let until = silentUntil.value { while now() < until { Thread.sleep(forTimeInterval: 0.02) } }
        return work()
    }

    func serve(_ request: LocalRunner.Request) -> (status: Int, body: Data) {
        func ok(_ value: JSON) -> (Int, Data) { (200, (["value": value] as JSON).data()) }
        switch request.key {
        case "GET /status": return ok(["ready": true, "message": "in-process"])
        case "POST /session": return ok(["sessionId": "inprocess-1"])
        case "DELETE /session", "POST /appium/settings": return ok(.null)
        case "GET /wda/screen": return ok(["screenSize": ["width": 390, "height": 844]])
        case "GET /wda/locked": return ok(false)
        case "GET /wda/activeAppInfo":
            return daemon(asksTheApp: true) { ok(["bundleId": "com.example.chat", "name": "Chat", "pid": 506]) }
        case "GET /source":
            return daemon(asksTheApp: true) {
                let rows: [JSON] = (0..<6).map { i in ["type": "XCUIElementTypeCell", "label": .string("Chat \(i)"), "rect": ["x": 0, "y": .number(Double(120 + i * 70)), "width": 390, "height": 70]] }
                return ok(["type": "XCUIElementTypeApplication", "label": "Chat", "rect": ["x": 0, "y": 0, "width": 390, "height": 844], "children": .array(rows)])
            }
        case "GET /screenshot": return daemon(asksTheApp: false) { ok(.string(Data("png".utf8).base64EncodedString())) }
        case "POST /wda/tap":
            return daemon(asksTheApp: false) {
                if let until = holdActionUntil.value { while now() < until { Thread.sleep(forTimeInterval: 0.02) } }
                touches.update { $0.append(now()) }
                return ok(.null)
            }
        case "POST /wda/homescreen":
            if escapeDelay.value > 0 { Thread.sleep(forTimeInterval: escapeDelay.value) }
            escapes.update { $0.append("home") }
            return ok(.null)
        case "POST /wda/apps/launch":
            if escapeDelay.value > 0 { Thread.sleep(forTimeInterval: escapeDelay.value) }
            let bundle = request.body?["bundleId"]?.string ?? ""
            escapes.update { $0.append("launch:\(bundle)") }
            return ok(.null)
        case "POST /wda/apps/activate":
            if escapeDelay.value > 0 { Thread.sleep(forTimeInterval: escapeDelay.value) }
            let bundle = request.body?["bundleId"]?.string ?? ""
            escapes.update { $0.append("activate:\(bundle)") }
            return ok(.null)
        default: return (404, (["value": ["error": "unknown command", "message": .string(request.key)]] as JSON).data())
        }
    }
}

final class LocalRunnerTests: XCTestCase {
    private func makeLocalCore(_ phone: Phone, heldFor: Double = 60, escapeTimeout: Double = 3, unanswered: @escaping LocalRunner.Unanswered = { nil }) -> (PokiCore, FakeHost) {
        let host = FakeHost()
        var config = CoreConfig(approvalWait: 0.3, toolDeadline: 6, actionCap: 2, readTimeout: 1, busyWait: 0.2, treeFormat: "json", humanize: false)
        config.sensitive.enabled = false
        config.resolveInstalledApp = { ["com.apple.Preferences", "com.apple.mobilesafari"].contains($0) ? $0 : nil }
        let lanes = LocalRunner(serve: { phone.serve($0) }, unanswered: unanswered)
        lanes.heldFor = heldFor
        lanes.escapeTimeout = escapeTimeout
        return (PokiCore(config: config, host: host, transport: lanes), host)
    }

    /// Seen on the phone (ESP-464): the chat app in front did not answer for 38 s, and the read that
    /// asked it held Poki's one queue all that time. 19 s in, the watchdog took the session for wedged
    /// and restarted it, which brought nothing back (the app still did not answer) and dropped the
    /// smaller tree limits the reads had come down to. A queue that is only waiting on an app is not
    /// restarted.
    func testAnAppThatDoesNotAnswerDoesNotRestartTheSession() async throws {
        let phone = Phone()
        let (core, host) = makeLocalCore(phone)
        core.runner.wedgedAfter = 1
        _ = await core.call("look", [:])
        phone.silentUntil.value = now() + 8
        let began = now()
        _ = await core.call("look", [:])
        // The read's 1.5 s, and up to 3 s waiting for a smaller re-read, not the 8 s of the app.
        XCTAssertLessThan(now() - began, 5.5, "the look returns within its own bounds")
        try await Task.sleep(nanoseconds: 6_000_000_000)
        XCTAssertEqual(host.restarts.value, 0, "a queue waiting on an app that does not answer is not wedged")
        try await Task.sleep(nanoseconds: 2_500_000_000)
        let after = await core.call("look", [:])
        XCTAssertTrue(after.text.contains("Chat 0"), "the tree comes as soon as the app answers: \(after.text)")
    }

    /// While the app in front does not answer, a touch sent to testmanagerd waits behind the request
    /// that asked the app and reaches the screen when the app answers, long after the agent was told
    /// it was not sent (seen on the phone before: swipes and taps landing after the agent had reported
    /// them failed). Nothing is sent while an earlier request is still unanswered, so nothing lands late.
    func testNoTouchLandsAfterTheAgentWasToldItWasNotSent() async throws {
        let phone = Phone()
        let (core, _) = makeLocalCore(phone)
        core.runner.wedgedAfter = 1
        _ = await core.call("look", [:])
        let answers = now() + 16
        phone.silentUntil.value = answers
        _ = await core.call("look", [:])
        var replies: [String] = []
        var slowest = 0.0
        while now() < answers - 2 {
            let began = now()
            let tap = await core.call("do", ["actions": [["tap": [100, 300]]]])
            slowest = max(slowest, now() - began)
            replies.append(String(tap.text.prefix(120)))
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        // Each waits at most the action's cap (2 s here) for the earlier request, then says not sent
        // with a picture, which waits at most a read's time and half a second (1.5 s here) when testmanagerd is held too.
        XCTAssertLessThan(slowest, 4.5, "a tap refused while a request is held answers within the action's cap and one picture")
        try await Task.sleep(nanoseconds: UInt64((answers - now() + 1) * 1_000_000_000))
        XCTAssertEqual(phone.touches.value.count, 0, "no touch landed after its call had answered: \(replies)")
        let later = await core.call("do", ["actions": [["tap": [100, 300]]]])
        XCTAssertFalse(later.isError, later.text)
        XCTAssertEqual(phone.touches.value.count, 1, "once the app answers, a tap goes through: \(later.text)")
    }

    /// On the phone, Poki's own process gives up on an app that does not answer before the request's
    /// caller does (the front-app lookup after 2 s, a snapshot after 6 s), so the request answers and
    /// nothing is held on the queue; that process still says what it waits on. Nothing that needs
    /// testmanagerd is sent meanwhile, at once and without a touch landing later; once it is through,
    /// a tap goes through.
    func testWhatThePhoneSideStillWaitsOnKeepsTouchesBack() async throws {
        let phone = Phone()
        let since = LockedBox<Double?>(nil)
        let (core, _) = makeLocalCore(phone, unanswered: { since.value.map { ("a lookup of the app in front", now() - $0) } })
        _ = await core.call("look", [:])
        since.value = now()
        let began = now()
        let tap = await core.call("do", ["actions": [["tap": [100, 300]]]])
        XCTAssertLessThan(now() - began, 1.5, "refused at once: \(tap.text)")
        XCTAssertTrue(tap.text.contains("not sent") || tap.text.contains("not_sent"), tap.text)
        XCTAssertEqual(phone.touches.value.count, 0, "nothing reached the screen")
        since.value = nil
        let later = await core.call("do", ["actions": [["tap": [100, 300]]]])
        XCTAssertFalse(later.isError, later.text)
        XCTAssertEqual(phone.touches.value.count, 1, "once it is through, a tap goes through: \(later.text)")
    }

    /// What must not get looser: a request still not through past testmanagerd's own limit (60 s on the
    /// phone, 3 s here) is a wedged queue, and the runner is restarted, also while the agent keeps
    /// calling and each call is refused at once. The new session then lets requests through again.
    func testARequestHeldPastTheDaemonsLimitStillRestartsTheRunner() async throws {
        let phone = Phone()
        let (core, host) = makeLocalCore(phone, heldFor: 3)
        core.runner.wedgedAfter = 1
        core.runner.busyLimit = 3
        _ = await core.call("look", [:])
        phone.silentUntil.value = now() + 15
        let until = now() + 9
        while now() < until, host.restarts.value == 0 {
            _ = await core.call("look", [:])
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
        XCTAssertGreaterThanOrEqual(host.restarts.value, 1, "a request held past the daemon's limit is a wedged runner")
    }

    /// A runner that says it is still serving a request (Poki's own process says so in its status) is
    /// busy, not wedged: it is left to finish. A runner that answers nothing is restarted as before,
    /// and so is one whose request has run past any deadline.
    func testARunnerThatSaysItIsBusyIsNotRestartedAndOneThatAnswersNothingIs() async throws {
        func held(waiting seconds: Double, status: @escaping FakeWDA.Route) async throws -> Int {
            let (core, wda, host) = makeCore { $0.readTimeout = 0.3 }
            core.runner.wedgedAfter = 0.5
            _ = await core.call("look", [:])
            let stuck: FakeWDA.Route = { _ in try await Task.sleep(nanoseconds: 20_000_000_000); return (200, ["value": .null]) }
            for key in ["GET /source", "GET /screenshot", "GET /wda/activeAppInfo"] { wda.set(key, stuck) }
            wda.set("GET /status", status)
            _ = await core.call("look", [:])
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            return host.restarts.value
        }
        let busy = try await held(waiting: 6) { _ in (200, ["value": ["ready": true, "busy": ["request": "GET /source", "seconds": 3]]]) }
        XCTAssertEqual(busy, 0, "a runner serving a request is left to finish")
        let silent = try await held(waiting: 10) { _ in try await Task.sleep(nanoseconds: 20_000_000_000); return (200, ["value": .null]) }
        XCTAssertGreaterThanOrEqual(silent, 1, "a runner that answers nothing is restarted")
        let overdue = try await held(waiting: 6) { _ in (200, ["value": ["ready": true, "busy": ["request": "GET /source", "seconds": 400]]]) }
        XCTAssertGreaterThanOrEqual(overdue, 1, "a request held past any deadline is a wedged runner")
    }

    /// When a read-only snapshot (`GET /source`) hangs because the foreground app's main thread is
    /// unresponsive, `LocalRunner` enters its held state for up to 60 s. Escape actions that switch
    /// away from the unresponsive app (`homescreen`, `launch`, `activate`) bypass the read-only hold
    /// immediately, while non-escape reads and touches stay refused.
    func testEscapeActionsBypassReadOnlyHeldRequestWhileReadsAndTapsStayBlocked() async throws {
        let phone = Phone()
        let lanes = LocalRunner(serve: { phone.serve($0) })
        lanes.heldFor = 60
        let base = URL(string: "http://127.0.0.1:8100")!
        phone.silentUntil.value = now() + 4

        do {
            _ = try await lanes.send(method: "GET", url: base.appendingPathComponent("session/s1/source"), body: nil, timeout: 0.1)
            XCTFail("expected GET /source to time out while the foreground app is silent")
        } catch TransportError.timedOut {}
        XCTAssertTrue(lanes.holdsARequest)

        // Non-escape reads and touches remain blocked while the read-only request is held.
        for (method, path) in [("GET", "session/s1/source"), ("GET", "session/s1/wda/activeAppInfo"), ("POST", "session/s1/wda/tap")] {
            let reply = try await lanes.send(method: method, url: base.appendingPathComponent(path), body: nil, timeout: 1)
            XCTAssertEqual(reply.status, 500, "\(method) \(path) must stay refused while held")
            let text = String(decoding: reply.body, as: UTF8.self)
            XCTAssertTrue(text.contains("not sent"), text)
        }

        // Escape actions bypass the read-only hold immediately without waiting 60 s.
        let began = now()
        let home = try await lanes.send(method: "POST", url: base.appendingPathComponent("wda/homescreen"), body: ([:] as JSON).data(), timeout: 8)
        let launch = try await lanes.send(method: "POST", url: base.appendingPathComponent("session/s1/wda/apps/launch"), body: (["bundleId": "com.apple.Preferences"] as JSON).data(), timeout: 8)
        let activate = try await lanes.send(method: "POST", url: base.appendingPathComponent("session/s1/wda/apps/activate"), body: (["bundleId": "com.apple.mobilesafari"] as JSON).data(), timeout: 8)
        XCTAssertLessThan(now() - began, 1.5, "escape actions must bypass the read-only hold immediately")
        XCTAssertEqual(home.status, 200, String(decoding: home.body, as: UTF8.self))
        XCTAssertEqual(launch.status, 200, String(decoding: launch.body, as: UTF8.self))
        XCTAssertEqual(activate.status, 200, String(decoding: activate.body, as: UTF8.self))
        XCTAssertEqual(phone.escapes.value, ["home", "launch:com.apple.Preferences", "activate:com.apple.mobilesafari"])
        XCTAssertTrue(phone.touches.value.isEmpty)

        // Non-escape requests stay guarded until the held read finishes.
        let stillBlocked = try await lanes.send(method: "GET", url: base.appendingPathComponent("session/s1/source"), body: nil, timeout: 1)
        XCTAssertEqual(stillBlocked.status, 500)
        phone.silentUntil.value = nil
    }

    /// On the phone, an unanswered accessibility query reported via `unanswered()` blocks touches
    /// and snapshots for up to 60 s, while `button home` and `launch` through `PokiCore` bypass it
    /// so the agent can leave the unresponsive app right away.
    func testEscapeActionsWorkThroughCoreWhenPhoneSideUnansweredHoldsAccessibility() async throws {
        let phone = Phone()
        let since = LockedBox<Double?>(nil)
        let (core, _) = makeLocalCore(phone, unanswered: { since.value.map { ("an accessibility request (pid 42)", now() - $0) } })
        _ = await core.call("look", [:])
        since.value = now()

        let tap = await core.call("do", ["actions": [["tap": [100, 300]]]])
        XCTAssertTrue(tap.text.contains("not sent") || tap.text.contains("not_sent"), tap.text)
        XCTAssertTrue(phone.touches.value.isEmpty)

        let began = now()
        let home = await core.call("do", ["actions": [["button": "home"]]])
        let launch = await core.call("do", ["actions": [["launch": "com.apple.Preferences"]]])
        let freshLaunch = await core.call("do", ["actions": [["launch": ["bundle": "com.apple.mobilesafari", "fresh": true]]]])
        XCTAssertLessThan(now() - began, 15.0)
        XCTAssertTrue(phone.escapes.value.contains("home"), "home escape must run: \(home.text)")
        XCTAssertTrue(phone.escapes.value.contains("activate:com.apple.Preferences"), "activate escape must run: \(launch.text)")
        XCTAssertTrue(phone.escapes.value.contains("launch:com.apple.mobilesafari"), "fresh launch escape must run: \(freshLaunch.text)")
        since.value = nil
    }

    /// End-to-end through `PokiCore.call("do", ...)`: when `look` times out on an unresponsive
    /// foreground app and establishes both `LocalRunner.held` and `Runner.stall` (`busyWith != nil`),
    /// pure escape actions (`button home`, `launch`, and fresh `launch`) bypass `waitUntilFree` and
    /// reach the phone, while touches, non-home buttons, and mixed batches stay blocked.
    func testCoreDoAllowsEscapeActionsWhileHeldByReadOnlyTimeoutAndBlocksNonEscape() async throws {
        let phone = Phone()
        let (core, _) = makeLocalCore(phone, heldFor: 60)
        _ = await core.call("look", [:])
        phone.silentUntil.value = now() + 12

        _ = await core.call("look", [:])
        XCTAssertNotNil(core.runner.busyWith, "timed-out look must establish Runner.stall")

        // Non-escape actions and mixed batches stay refused while the read is held.
        let tap = await core.call("do", ["actions": [["tap": [100, 300]]]])
        XCTAssertTrue(tap.text.contains("not_sent") || tap.text.contains("not sent"), tap.text)
        let lock = await core.call("do", ["actions": [["button": "lock"]]])
        XCTAssertTrue(lock.text.contains("not_sent") || lock.text.contains("not sent"), lock.text)
        let mixed = await core.call("do", ["actions": [["button": "home"], ["tap": [100, 300]]]])
        XCTAssertTrue(mixed.text.contains("not_sent") || mixed.text.contains("not sent"), mixed.text)
        XCTAssertTrue(phone.touches.value.isEmpty)
        XCTAssertTrue(phone.escapes.value.isEmpty)

        // Pure escape actions go through `PokiCore` immediately despite `Runner.stall`.
        let home = await core.call("do", ["actions": [["button": "home"]]])
        let activate = await core.call("do", ["actions": [["launch": "com.apple.Preferences"]]])
        let fresh = await core.call("do", ["actions": [["launch": ["bundle": "com.apple.mobilesafari", "fresh": true]]]])
        XCTAssertTrue(phone.escapes.value.contains("home"), "home must bypass stall through PokiCore: \(home.text)")
        XCTAssertTrue(phone.escapes.value.contains("activate:com.apple.Preferences"), "activate must bypass stall through PokiCore: \(activate.text)")
        XCTAssertTrue(phone.escapes.value.contains("launch:com.apple.mobilesafari"), "fresh launch must bypass stall through PokiCore: \(fresh.text)")
        XCTAssertTrue(phone.touches.value.isEmpty)
        phone.silentUntil.value = nil
    }

    /// When a read-only hold reaches `heldFor` and triggers a watchdog restart while a later
    /// `heldEscape` is still younger than `heldFor`, restarting the runner clears the orphaned
    /// `heldEscape` slot so subsequent calls never deadlock on permanent HTTP 500 refusals.
    func testRestartClearsHeldEscapeAndNeverDeadlocksSubsequentRequests() async throws {
        let phone = Phone()
        let (core, host) = makeLocalCore(phone, heldFor: 1.6, escapeTimeout: 0.3)
        core.runner.wedgedAfter = 0.4
        core.runner.busyLimit = 1.6
        _ = await core.call("look", [:])

        phone.silentUntil.value = now() + 5
        phone.escapeDelay.value = 3.5
        _ = await core.call("look", [:])

        // Trigger a stuck escape partway through the read-only hold so heldEscape is newer than held.
        try await Task.sleep(nanoseconds: 500_000_000)
        _ = await core.call("do", ["actions": [["button": "home"]]])

        // Wait for the watchdog to restart the runner once the original hold passes busyLimit.
        let waitUntil = now() + 5
        while now() < waitUntil, host.restarts.value == 0 {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertGreaterThanOrEqual(host.restarts.value, 1, "watchdog must restart after original hold expires")

        // Once the phone recovers, requests must succeed instead of hanging behind an orphaned heldEscape.
        phone.silentUntil.value = nil
        phone.escapeDelay.value = 0
        let recovered = await core.call("look", [:])
        XCTAssertFalse(recovered.isError, "look after restart must not deadlock behind heldEscape: \(recovered.text)")
        XCTAssertTrue(recovered.text.contains("Chat 0"), recovered.text)
    }

    /// If the original read-only hold finishes on its own before `heldFor` while a bypassing escape
    /// action remains stuck past `heldFor`, the watchdog still restarts the runner.
    func testHeldEscapeOutlivingInitialReadStillTriggersWatchdogRestart() async throws {
        let phone = Phone()
        let host = FakeHost()
        var config = CoreConfig(approvalWait: 0.3, toolDeadline: 6, actionCap: 2, readTimeout: 0.4, busyWait: 0.2, treeFormat: "json", humanize: false)
        config.sensitive.enabled = false
        config.resolveInstalledApp = { ["com.apple.Preferences", "com.apple.mobilesafari"].contains($0) ? $0 : nil }
        let lanes = LocalRunner(serve: { phone.serve($0) })
        lanes.heldFor = 2.0
        lanes.escapeTimeout = 0.25
        let core = PokiCore(config: config, host: host, transport: lanes)
        core.runner.wedgedAfter = 0.3
        core.runner.busyLimit = 2.0
        _ = await core.call("look", [:])

        // GET /source times out at ~0.9 s (entering held) and finishes at ~1.4 s (before heldFor = 2.0 s),
        // while the bypassing homescreen action stays stuck past heldFor = 2.0 s.
        phone.silentUntil.value = now() + 1.4
        phone.escapeDelay.value = 5.0
        _ = await core.call("look", [:])
        _ = await core.call("do", ["actions": [["button": "home"]]])

        let deadline = now() + 6
        while now() < deadline, host.restarts.value == 0 {
            _ = await core.call("look", [:])
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        XCTAssertGreaterThanOrEqual(host.restarts.value, 1, "stuck heldEscape must still trigger watchdog restart")
        phone.silentUntil.value = nil
        phone.escapeDelay.value = 0
    }

    /// Escape bypass only applies to a read-only hold within `heldFor`. A held touch action or a
    /// read held past `heldFor` (wedged runner) must keep blocking escape actions.
    func testEscapeActionsDoNotBypassNonReadHeldRequestOrOverdueHold() async throws {
        let base = URL(string: "http://127.0.0.1:8100")!

        // Non-read held request: POST /wda/tap times out and is held.
        do {
            let phone = Phone()
            let lanes = LocalRunner(serve: { phone.serve($0) })
            lanes.heldFor = 60
            phone.holdActionUntil.value = now() + 3
            do {
                _ = try await lanes.send(method: "POST", url: base.appendingPathComponent("session/s1/wda/tap"), body: ([:] as JSON).data(), timeout: 0.1)
                XCTFail("expected tap to time out")
            } catch TransportError.timedOut {}

            for (path, body) in [
                ("wda/homescreen", ([:] as JSON).data()),
                ("session/s1/wda/apps/launch", (["bundleId": "com.apple.Preferences"] as JSON).data()),
                ("session/s1/wda/apps/activate", (["bundleId": "com.apple.Preferences"] as JSON).data()),
            ] {
                let reply = try await lanes.send(method: "POST", url: base.appendingPathComponent(path), body: body, timeout: 1)
                XCTAssertEqual(reply.status, 500, "\(path) must not bypass a held non-read action")
            }
            XCTAssertTrue(phone.escapes.value.isEmpty)
            phone.holdActionUntil.value = nil
        }

        // Overdue read-only hold past heldFor: runner is wedged and waiting for restart.
        do {
            let phone = Phone()
            let lanes = LocalRunner(serve: { phone.serve($0) })
            lanes.heldFor = 0.5
            phone.silentUntil.value = now() + 3
            do {
                _ = try await lanes.send(method: "GET", url: base.appendingPathComponent("session/s1/source"), body: nil, timeout: 0.05)
                XCTFail("expected GET /source to time out")
            } catch TransportError.timedOut {}
            try await Task.sleep(nanoseconds: 650_000_000)

            let reply = try await lanes.send(method: "POST", url: base.appendingPathComponent("wda/homescreen"), body: ([:] as JSON).data(), timeout: 1)
            XCTAssertEqual(reply.status, 500, "escape must not bypass a hold past heldFor")
            XCTAssertTrue(phone.escapes.value.isEmpty)
            phone.silentUntil.value = nil
        }
    }

    /// An escape action bypassing a read-only hold uses the explicit short `escapeTimeout` instead
    /// of waiting the caller's full action timeout, and if it hangs it blocks subsequent escape
    /// attempts from stacking behind it.
    func testEscapeBypassUsesShortTimeoutAndBlocksSubsequentEscapesWhenStuck() async throws {
        let phone = Phone()
        let lanes = LocalRunner(serve: { phone.serve($0) })
        lanes.heldFor = 60
        lanes.escapeTimeout = 0.4
        let base = URL(string: "http://127.0.0.1:8100")!
        phone.silentUntil.value = now() + 4
        phone.escapeDelay.value = 2.0

        do {
            _ = try await lanes.send(method: "GET", url: base.appendingPathComponent("session/s1/source"), body: nil, timeout: 0.1)
            XCTFail("expected GET /source to time out")
        } catch TransportError.timedOut {}

        let began = now()
        do {
            _ = try await lanes.send(method: "POST", url: base.appendingPathComponent("wda/homescreen"), body: ([:] as JSON).data(), timeout: 8)
            XCTFail("expected hung escape action to time out at escapeTimeout")
        } catch TransportError.timedOut {}
        XCTAssertLessThan(now() - began, 1.5, "escape bypass must time out near escapeTimeout, not the 8 s caller timeout")

        let second = try await lanes.send(method: "POST", url: base.appendingPathComponent("session/s1/wda/apps/activate"), body: (["bundleId": "com.apple.Preferences"] as JSON).data(), timeout: 1)
        XCTAssertEqual(second.status, 500, "a stuck escape action must block subsequent escape actions")
        phone.silentUntil.value = nil
    }

    /// When `recoverSnapshot` fails because the foreground app is unresponsive, the returned notes
    /// tell the agent to try `launch` another app or `button home` first, then `handoff` if still
    /// unresponsive. A non-unresponsive recovery failure (wrong foreground app) omits that guidance.
    func testRecoverSnapshotAddsEscapeGuidanceForUnresponsiveForegroundApp() async {
        // Case 1: foreground app stays unresponsive through shallow recovery retry.
        do {
            let (core, wda, _) = makeCore { $0.sensitive.enabled = false }
            _ = await core.call("look", [:])
            wda.set("GET /source") { _ in
                (500, ["value": ["error": "unknown error", "message": "no element tree: app_unresponsive: the app in front is busy"]])
            }
            wda.set("GET /screenshot") { _ in (500, ["value": ["error": "no screenshot"]]) }

            let failed = await core.call("look", [:])
            XCTAssertTrue(failed.isError, failed.text)
            XCTAssertTrue(failed.text.contains("launch"), "expected launch guidance: \(failed.text)")
            XCTAssertTrue(failed.text.contains("button home"), "expected button home guidance: \(failed.text)")
            XCTAssertTrue(failed.text.contains("handoff"), "expected handoff guidance: \(failed.text)")
        }

        // Case 2: LocalRunner holds accessibility via unanswered() (both pid query and front-app lookup).
        for holder in ["an accessibility request (pid 42)", "a lookup of the app in front", "GET /wda/activeAppInfo"] {
            let phone = Phone()
            let since = LockedBox<Double?>(nil)
            let (core, _) = makeLocalCore(phone, unanswered: { since.value.map { (holder, now() - $0) } })
            _ = await core.call("look", [:])
            since.value = now()

            let failed = await core.call("look", [:])
            XCTAssertTrue(failed.text.contains("launch"), "expected launch guidance for \(holder): \(failed.text)")
            XCTAssertTrue(failed.text.contains("button home"), "expected button home guidance for \(holder): \(failed.text)")
            XCTAssertTrue(failed.text.contains("handoff"), "expected handoff guidance for \(holder): \(failed.text)")
            since.value = nil
        }

        // Case 3: system-level accessibility_unresponsive must not emit foreground-app guidance.
        do {
            let (core, wda, _) = makeCore { $0.sensitive.enabled = false }
            _ = await core.call("look", [:])
            wda.set("GET /source") { _ in
                (500, ["value": ["error": "unknown error", "message": "no element tree: accessibility_unresponsive: system daemon busy"]])
            }
            wda.set("GET /screenshot") { _ in (500, ["value": ["error": "no screenshot"]]) }

            let failed = await core.call("look", [:])
            XCTAssertTrue(failed.isError, failed.text)
            XCTAssertFalse(failed.text.contains("foreground app is unresponsive"), "system-level failure must not blame foreground app: \(failed.text)")
            XCTAssertFalse(failed.text.contains("handoff"), failed.text)
        }

        // Case 4: cancellation while waiting on /status in recoverSnapshot must not emit escape guidance.
        do {
            let (core, wda, _) = makeCore { $0.sensitive.enabled = false }
            _ = await core.call("look", [:])
            let cancellation = PhoneOperationCancellation()
            wda.set("GET /status") { _ in
                cancellation.cancel()
                return (200, ["value": ["ready": true, "busy": ["request": "GET /source", "seconds": 5]]])
            }
            let reading = await PhoneOperationCancellation.$current.withValue(cancellation) {
                await core.runner.recoverSnapshot(started: now(), until: now() + 1.0, format: "json", expectedApp: nil, wantPicture: false, unresponsiveApp: true)
            }
            let joined = reading.notes.joined(separator: " ")
            XCTAssertFalse(joined.contains("foreground app is unresponsive"), "cancelled recovery must not emit escape guidance: \(joined)")
            XCTAssertFalse(joined.contains("handoff"), joined)
        }

        // Case 5: screenSize display error (target_display_unavailable) during busyWith check must not emit escape guidance.
        do {
            let (core, wda, _) = makeCore { $0.sensitive.enabled = false; $0.readTimeout = 0.2 }
            _ = await core.call("look", [:])
            wda.set("GET /source") { _ in
                try await Task.sleep(nanoseconds: 1_500_000_000)
                return (200, ["value": .null])
            }
            _ = try? await core.runner.tree(timeout: 0.1, format: "json")
            XCTAssertNotNil(core.runner.busyWith)
            wda.set("GET /status") { _ in (200, ["value": ["ready": true]]) }
            wda.set("GET /wda/screen") { _ in
                (500, ["value": ["error": "unknown error", "message": "target_display_unavailable: read the active screen again"]])
            }
            let reading = await core.runner.recoverSnapshot(started: now(), until: now() + 3.0, format: "json", expectedApp: nil, wantPicture: false, unresponsiveApp: true)
            let joined = reading.notes.joined(separator: " ")
            XCTAssertFalse(joined.contains("foreground app is unresponsive"), "display error must not emit escape guidance: \(joined)")
            XCTAssertFalse(joined.contains("handoff"), joined)
        }

        // Case 6: foreground app is responsive, but recovery rejects a mismatched app.
        do {
            let (core, wda, _) = makeCore { $0.sensitive.enabled = false }
            _ = await core.call("look", [:])
            let depth = LockedBox(50)
            wda.set("POST /appium/settings") { body in
                if let requested = body?["settings"]?["snapshotMaxDepth"]?.int { depth.value = requested }
                return (200, ["value": .null])
            }
            wda.set("GET /wda/activeAppInfo") { _ in (200, ["value": ["bundleId": "com.example.other", "name": "Other"]]) }
            wda.set("GET /source") { _ in
                if depth.value > 12 {
                    return (500, ["value": ["error": "unknown error", "message": "not sent: the app in front has not answered an accessibility request (pid 42) for 5 s (its main thread is busy)"]])
                }
                return (200, ["value": ["type": "XCUIElementTypeApplication", "label": "Other", "rect": ["x": 0, "y": 0, "width": 390, "height": 844], "children": [["type": "XCUIElementTypeButton", "label": "OK", "rect": ["x": 10, "y": 100, "width": 100, "height": 44]]]]])
            }
            wda.set("GET /screenshot") { _ in (500, ["value": ["error": "no screenshot"]]) }

            let failed = await core.call("look", [:])
            XCTAssertTrue(failed.isError, failed.text)
            XCTAssertTrue(failed.text.contains("accessibility is busy or the current screen could not be confirmed"), failed.text)
            XCTAssertFalse(failed.text.contains("handoff"), "mismatched responsive app should not emit unresponsive escape guidance: \(failed.text)")
        }
    }
}
