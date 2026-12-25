import XCTest
@testable import Poki

@MainActor
private final class FakeSignerTransport {
    var statusValue: [String: Any]
    var latestValue: [String: Any]
    var prepareError: SignerError?
    var finishError: SignerError?
    var teamsError: SignerError?
    /// The next teams answer fails with teamsError, the ones after it go through.
    var teamsFailsOnce = false
    var signInError: SignerError?
    var installError: SignerError?
    var statusError: SignerError?
    var failStatusAfterPrepare: SignerError?
    var finishClearsPendingAndRequiresReauth = false
    var holdTeams = false
    var preparedBundleID: String
    var preparedTeamID: String?
    var autoSelectTeamOnPrepare: String?
    var switchAppleIDOnPrepare: String?
    var pendingAppleID: String?
    private var heldTeams: [CheckedContinuation<Void, Never>] = []
    private(set) var ops: [String] = []
    private(set) var requests: [[String: Any]] = []

    init(
        signedIn: Bool = true,
        needsCode: Bool = false,
        rateLimited: Bool = false,
        latestVersion: String = "0.0.1",
        latestBuild: String = "1",
        appleID: String = "tester@example.com",
        teamID: String? = "TEAMID1234",
        preparedBundleID: String = Bundle.main.bundleIdentifier ?? "nz.zheha.poki",
        preparedTeamID: String? = "TEAMID1234"
    ) {
        var status: [String: Any] = [
            "signed_in": signedIn,
            "needs_code": needsCode,
            "rate_limited": rateLimited,
            "apple_id": appleID,
            "name": "Tester",
            "keeps_password": true,
            "anisette": "https://ani.example.com",
            "channel": "beta",
            "channels": [["id": "beta", "title": "Beta"]],
        ]
        if let teamID { status["team_id"] = teamID }
        self.statusValue = status
        self.preparedBundleID = preparedBundleID
        self.preparedTeamID = preparedTeamID
        self.latestValue = [
            "tag": "app-\(latestVersion)-beta.\(latestBuild)",
            "version": latestVersion,
            "build": latestBuild,
            "channel": "beta",
        ]
    }

    func releaseTeams() {
        let waiting = heldTeams
        heldTeams = []
        for continuation in waiting { continuation.resume() }
    }

    func send(_ request: [String: Any], _ progress: (@Sendable ([String: Any]) -> Void)?) async throws -> Data {
        let op = request["op"] as? String ?? ""
        ops.append(op)
        requests.append(request)
        switch op {
        case "status":
            if let statusError { throw statusError }
            return try JSONSerialization.data(withJSONObject: ["v": statusValue])
        case "check_update":
            return try JSONSerialization.data(withJSONObject: ["v": latestValue])
        case "teams":
            if holdTeams {
                await withCheckedContinuation { heldTeams.append($0) }
            }
            if let teamsError {
                if teamsFailsOnce { self.teamsError = nil }
                throw teamsError
            }
            let activeTeam = statusValue["team_id"] as? String ?? "TEAMID1234"
            return try JSONSerialization.data(withJSONObject: [
                "v": [["team_id": activeTeam, "name": "Tester", "kind": "Individual", "is_free": true]],
            ])
        case "prepare":
            if let prepareError { throw prepareError }
            if let autoTeam = autoSelectTeamOnPrepare {
                statusValue["team_id"] = autoTeam
            }
            if let switched = switchAppleIDOnPrepare {
                statusValue["apple_id"] = switched
            }
            if let nextStatusError = failStatusAfterPrepare {
                statusError = nextStatusError
            }
            var prepared: [String: Any] = [
                "kind": request["kind"] as? String ?? "update",
                "ipa": "/tmp/nonexistent-poki.ipa",
                "bundle_id": preparedBundleID,
                "version": latestValue["version"] ?? "9.9.9",
                "build": latestValue["build"] ?? "999",
                "tag": latestValue["tag"] ?? "app-9.9.9",
                "team_name": "Tester",
                "team_is_free": true,
                "profile_expires_at": 4_102_444_800,
                "prepared_at": 1_700_000_000,
            ]
            if let preparedTeamID { prepared["team_id"] = preparedTeamID }
            return try JSONSerialization.data(withJSONObject: ["v": prepared])
        case "install":
            if let installError { throw installError }
            return try JSONSerialization.data(withJSONObject: ["v": ["installed": true]])
        case "sign_in":
            if let signInError { throw signInError }
            statusValue["needs_code"] = false
            statusValue["needs_reauth"] = false
            statusValue["signed_in"] = true
            if let id = request["apple_id"] as? String {
                statusValue["apple_id"] = id
            }
            return try JSONSerialization.data(withJSONObject: ["v": ["needs_code": false]])
        case "finish_sign_in":
            if let finishError {
                if finishClearsPendingAndRequiresReauth {
                    statusValue["needs_code"] = false
                    statusValue["signed_in"] = false
                    statusValue["needs_reauth"] = true
                }
                throw finishError
            }
            statusValue["needs_code"] = false
            statusValue["needs_reauth"] = false
            statusValue["signed_in"] = true
            if let pendingAppleID {
                statusValue["apple_id"] = pendingAppleID
            }
            return try JSONSerialization.data(withJSONObject: ["v": [:]])
        case "sign_out":
            statusValue["signed_in"] = false
            statusValue["needs_code"] = false
            statusValue["needs_reauth"] = false
            statusValue.removeValue(forKey: "apple_id")
            statusValue.removeValue(forKey: "team_id")
            return try JSONSerialization.data(withJSONObject: ["v": [:]])
        case "choose_team":
            if let teamID = request["team_id"] as? String {
                statusValue["team_id"] = teamID
            }
            return try JSONSerialization.data(withJSONObject: ["v": [:]])
        case "cancel_sign_in":
            statusValue["needs_code"] = false
            return try JSONSerialization.data(withJSONObject: ["v": [:]])
        case "resend_code":
            let next = Int64(Date().timeIntervalSince1970) + 60
            statusValue["resend_available_at"] = next
            return try JSONSerialization.data(withJSONObject: ["v": ["resend_available_at": next]])
        default:
            return try JSONSerialization.data(withJSONObject: ["v": NSNull()])
        }
    }
}

@MainActor
final class SelfSignerTests: XCTestCase {
    private func settle() async {
        for _ in 0..<40 { await Task.yield() }
    }

    func testDueUpdatePreflightsAndResumesWithTheRestoredPhoneConnection() async throws {
        throw XCTSkip("Ishoki never looks up or offers the Poki project's releases (SelfSigner.updateAvailable)")
        let fake = FakeSignerTransport(latestVersion: "99.0.0", latestBuild: "999")
        let signer = SelfSigner(transport: { req, prog in try await fake.send(req, prog) })
        var connected = false
        signer.phone = { connected ? ["host": "10.7.0.1"] : nil }
        signer.ensurePhoneConnection = { automatic in
            XCTAssertTrue(automatic)
            XCTAssertFalse(fake.ops.contains("prepare"), "Signing cannot start while loopback is down")
            await Task.yield()
            connected = true
            return true
        }
        await signer.reload()
        _ = await signer.checkLatest()

        XCTAssertEqual(fake.ops.filter { $0 == "prepare" }.count, 1)
        XCTAssertEqual(signer.ready["update"]?.version, "99.0.0")
        XCTAssertFalse(fake.ops.contains("install"), "Automatic preparation must not install")
    }

    func testRenewalInstallStopsWhenFreshPreflightCannotRestoreLoopback() async {
        let fake = FakeSignerTransport(latestVersion: "99.0.0", latestBuild: "999")
        let signer = SelfSigner(transport: { req, prog in try await fake.send(req, prog) })
        signer.phone = { ["host": "10.7.0.1"] }
        signer.isIdle = { true }
        await signer.prepare(kind: "refresh")
        XCTAssertEqual(signer.next?.kind, "refresh")
        var attempts = 0
        signer.ensurePhoneConnection = { automatic in
            XCTAssertFalse(automatic)
            attempts += 1
            return false
        }
        await signer.install()

        XCTAssertEqual(attempts, 1)
        XCTAssertFalse(fake.ops.contains("install"), "A previously reachable phone is not enough to install")
        XCTAssertEqual(signer.installFinish, .idle)
    }

    func testRenewalRetriesExplainTheSameOutageWithoutRelaunchingRecovery() async {
        let fake = FakeSignerTransport(latestVersion: "99.0.0", latestBuild: "999")
        let signer = SelfSigner(transport: { req, prog in try await fake.send(req, prog) })
        signer.phone = { ["host": "10.7.0.1"] }
        signer.isIdle = { true }
        await signer.prepare(kind: "refresh")
        XCTAssertEqual(signer.next?.kind, "refresh")
        signer.phone = { nil }
        signer.whyUnreachable = { .cellular }

        var startedAt: Date?
        var launches = 0
        var alerts = 0
        let recovery = LoopbackRecovery(
            timeout: .milliseconds(25), interval: .milliseconds(2), active: { true },
            canRun: { true }, canInterrupt: { _ in true }, stillNeeded: { _ in true },
            status: { (false, startedAt) }, check: { startedAt = Date() },
            launch: { launches += 1; return {} }, onFailure: { alerts += 1 }
        )
        signer.ensurePhoneConnection = { automatic in
            await recovery.restore(for: automatic ? .automaticSigning : .signing)
        }
        signer.loopbackRecoveryAttempted = { recovery.attemptedDuringOutage }

        await signer.prepare(kind: "refresh")
        XCTAssertNil(signer.lastError, "The first timeout is reported by the recovery alert")
        XCTAssertTrue(recovery.failurePending)
        recovery.dismissFailure()
        await signer.prepare(kind: "refresh", automatic: true)
        XCTAssertNil(signer.lastError, "Automatic retries stay quiet")

        await signer.prepare(kind: "refresh")
        XCTAssertEqual(signer.shownError, LoopbackRecovery.retryHelp, "Prepare Renewal Now explains the blocked retry inline")

        let installSigner = SelfSigner(transport: { req, prog in try await fake.send(req, prog) })
        installSigner.phone = { ["host": "10.7.0.1"] }
        installSigner.isIdle = { true }
        await installSigner.prepare(kind: "refresh")
        installSigner.phone = { nil }
        installSigner.whyUnreachable = signer.whyUnreachable
        installSigner.ensurePhoneConnection = signer.ensurePhoneConnection
        installSigner.loopbackRecoveryAttempted = signer.loopbackRecoveryAttempted

        await installSigner.install()
        XCTAssertEqual(installSigner.shownError, LoopbackRecovery.retryHelp, "Install Renewal explains the blocked retry inline")
        XCTAssertEqual(fake.ops.filter { $0 == "prepare" }.count, 2, "The only prepares were the two cached fixtures")
        XCTAssertFalse(fake.ops.contains("install"))
        XCTAssertEqual(launches, 1)
        XCTAssertEqual(alerts, 1)
        XCTAssertFalse(recovery.failurePending)
    }

    func testMaintainThrottlesChannelChecksEvenWhenSignedInWithLoopback() async throws {
        throw XCTSkip("Ishoki never looks up or offers the Poki project's releases (SelfSigner.updateAvailable)")
        let fake = FakeSignerTransport(signedIn: true, needsCode: false, latestVersion: "0.0.1", latestBuild: "1")
        let signer = SelfSigner(transport: { req, prog in try await fake.send(req, prog) })
        signer.phone = { ["host": "10.7.0.1"] }
        await signer.reload()

        signer.maintain()
        await settle()
        XCTAssertEqual(fake.ops.filter { $0 == "check_update" }.count, 1)

        for _ in 0..<5 {
            signer.maintain()
            await settle()
        }
        XCTAssertEqual(fake.ops.filter { $0 == "check_update" }.count, 1, "repeated foreground or loopback transitions within 3 hours must not re-query the channel")
    }

    func testWaitingForVerificationCodeBlocksBackgroundSigningAndTeamLoads() async {
        let fake = FakeSignerTransport(signedIn: true, needsCode: true, latestVersion: "99.0.0", latestBuild: "999")
        let signer = SelfSigner(transport: { req, prog in try await fake.send(req, prog) })
        signer.phone = { ["host": "10.7.0.1"] }
        await signer.reload()

        signer.maintain()
        await settle()
        _ = await signer.checkLatest()
        await signer.loadTeams()

        XCTAssertFalse(fake.ops.contains("prepare"), "auto-prepare must stay quiet until the user enters the verification code")
        XCTAssertFalse(fake.ops.contains("teams"), "loading teams must not run while a verification code is pending")
    }

    func testRateLimitedAccountBlocksBackgroundSigningAndFailedAutoPrepareBacksOff() async throws {
        throw XCTSkip("Ishoki never looks up or offers the Poki project's releases (SelfSigner.updateAvailable)")
        let fake = FakeSignerTransport(signedIn: true, needsCode: false, rateLimited: true, latestVersion: "99.0.0", latestBuild: "999")
        let signer = SelfSigner(transport: { req, prog in try await fake.send(req, prog) })
        signer.phone = { ["host": "10.7.0.1"] }
        await signer.reload()

        signer.maintain()
        await settle()
        _ = await signer.checkLatest()
        await signer.loadTeams()
        XCTAssertFalse(fake.ops.contains("prepare"))
        XCTAssertFalse(fake.ops.contains("teams"))

        fake.statusValue["rate_limited"] = false
        fake.prepareError = SignerError(message: "Apple has had too many sign-in attempts or codes for this Apple Account.", code: "apple_account_limit")
        await signer.reload()

        _ = await signer.checkLatest()
        XCTAssertEqual(fake.ops.filter { $0 == "prepare" }.count, 1)

        _ = await signer.checkLatest()
        signer.maintain()
        await settle()
        XCTAssertEqual(fake.ops.filter { $0 == "prepare" }.count, 1, "failed automatic prepare must back off instead of retrying on every foreground wake")
    }

    func testConcurrentLoadTeamsCoalescesIntoSingleBridgeCall() async {
        let fake = FakeSignerTransport(signedIn: true, needsCode: false)
        fake.holdTeams = true
        let signer = SelfSigner(transport: { req, prog in try await fake.send(req, prog) })
        await signer.reload()

        let first = Task { await signer.loadTeams() }
        await settle()
        let second = Task { await signer.loadTeams() }
        await settle()
        fake.releaseTeams()
        await first.value
        await second.value

        XCTAssertEqual(fake.ops.filter { $0 == "teams" }.count, 1)
    }

    func testExpiredAppleSessionOffersSignInAgainUntilSignedIn() async {
        let fake = FakeSignerTransport(signedIn: true)
        fake.teamsError = SignerError(message: SelfSigner.sessionExpiredMessage, code: SelfSigner.sessionExpiredCode)
        let signer = SelfSigner(transport: { req, prog in try await fake.send(req, prog) })
        await signer.reload()

        await signer.loadTeams()
        XCTAssertTrue(signer.sessionExpired, "an expired Apple session must surface Sign In Again even while an account is stored")
        XCTAssertTrue(signer.signedIn)

        fake.teamsError = nil
        await signer.signIn(appleID: "tester@example.com", password: "pw", keepPassword: true)
        XCTAssertFalse(signer.sessionExpired)
        XCTAssertNil(signer.lastError)
    }

    func testOtherSignerFailuresDoNotAskToSignInAgain() async {
        let fake = FakeSignerTransport(signedIn: true)
        fake.teamsError = SignerError(message: "This Apple ID has no developer team.", code: "message")
        let signer = SelfSigner(transport: { req, prog in try await fake.send(req, prog) })
        await signer.reload()
        await signer.loadTeams()
        XCTAssertFalse(signer.sessionExpired)
        XCTAssertNotNil(signer.lastError)
    }

    private func expiredSigner(_ fake: FakeSignerTransport) async -> SelfSigner {
        fake.teamsError = SignerError(message: SelfSigner.sessionExpiredMessage, code: SelfSigner.sessionExpiredCode)
        let signer = SelfSigner(transport: { req, prog in try await fake.send(req, prog) })
        signer.phone = { ["host": "10.7.0.1"] }
        await signer.reload()
        await signer.loadTeams()
        XCTAssertTrue(signer.sessionExpired)
        return signer
    }

    func testAFailedSignInAgainStillShowsItsError() async {
        let fake = FakeSignerTransport(signedIn: true)
        let signer = await expiredSigner(fake)
        XCTAssertEqual(signer.lastError, SelfSigner.sessionExpiredMessage)
        XCTAssertNil(signer.shownError, "the Sign In Again row says it, so Apple's sentence is not repeated under it")

        fake.signInError = SignerError(message: "Your Apple ID or password was entered incorrectly.", code: "apple")
        await signer.signIn(appleID: "tester@example.com", password: "wrong", keepPassword: false)
        XCTAssertTrue(signer.sessionExpired, "the sign-in did not go through, so Sign In Again stays")
        XCTAssertEqual(signer.shownError, "Your Apple ID or password was entered incorrectly.", "a failed Sign In Again must say why")
        XCTAssertEqual(fake.ops.filter { $0 == "teams" }.count, 1, "a sign-in that failed asks Apple for no teams")
    }

    func testATeamsCheckStillOutCannotMarkANewSignInExpired() async {
        let fake = FakeSignerTransport(signedIn: true)
        let signer = await expiredSigner(fake)

        // The Apple Account page checks again when it opens, and the person signs in before Apple answers.
        fake.teamsFailsOnce = true
        fake.holdTeams = true
        let check = Task { await signer.loadTeams() }
        await settle()
        let signIn = Task { await signer.signIn(appleID: "tester@example.com", password: "pw", keepPassword: false) }
        await settle()
        XCTAssertFalse(fake.ops.contains("sign_in"), "the sign-in waits for the check still out")

        fake.holdTeams = false
        fake.releaseTeams()
        await check.value
        await signIn.value
        XCTAssertFalse(signer.sessionExpired, "the old session's answer must not outlast the new sign-in")
        XCTAssertNil(signer.shownError)
    }

    func testAGoodRenewalClearsSignInAgain() async {
        let fake = FakeSignerTransport(signedIn: true)
        let signer = await expiredSigner(fake)
        await signer.prepare(kind: "refresh")
        XCTAssertFalse(signer.sessionExpired, "a renewal went through Apple's developer service, so its sign-in works again")
        XCTAssertNil(signer.lastError)
    }

    func testCancelSignInClearsPendingAndAllowsSwitchingAppleAccount() async {
        let fake = FakeSignerTransport(signedIn: false, needsCode: true)
        fake.finishError = SignerError(
            message: "That verification code is incorrect. Check the 6-digit code and enter the newest code you received.",
            code: "needs_person"
        )
        let signer = SelfSigner(transport: { req, prog in try await fake.send(req, prog) })
        await signer.reload()
        signer.presentCodeSheet()

        await signer.finishSignIn(code: "000000")
        XCTAssertTrue(signer.needsCode)
        XCTAssertNotNil(signer.lastError)

        await signer.cancelSignIn()
        XCTAssertTrue(fake.ops.contains("cancel_sign_in"))
        XCTAssertFalse(signer.needsCode, "cancelling sign-in must clear needsCode so user can switch Apple Accounts")
        XCTAssertFalse(signer.signedIn)
        XCTAssertFalse(signer.needsCodeSheet)
        XCTAssertNil(signer.lastError)
    }

    func testResendCodeEnforcesSixtySecondCooldownAndRateLimitWaitDisplay() async {
        let fake = FakeSignerTransport(signedIn: false, needsCode: true)
        let signer = SelfSigner(transport: { req, prog in try await fake.send(req, prog) })
        await signer.reload()

        let start = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(signer.canResendCode(at: start))

        await signer.resendCode(now: start)
        XCTAssertEqual(fake.ops.filter { $0 == "resend_code" }.count, 1)

        fake.statusValue["resend_available_at"] = Int64(start.timeIntervalSince1970) + 60
        await signer.reload()

        let tenSecondsLater = start.addingTimeInterval(10)
        XCTAssertFalse(signer.canResendCode(at: tenSecondsLater))
        XCTAssertEqual(signer.resendCooldownSeconds(at: tenSecondsLater), 50)
        await signer.resendCode(now: tenSecondsLater)
        XCTAssertEqual(fake.ops.filter { $0 == "resend_code" }.count, 1, "must not resend during 60s cooldown")

        fake.statusValue["rate_limited"] = true
        fake.statusValue["rate_limited_until"] = Int64(start.timeIntervalSince1970) + 2700
        await signer.reload()
        XCTAssertFalse(signer.canResendCode(at: start.addingTimeInterval(120)))
        let label = signer.resendButtonTitle(at: start)
        XCTAssertTrue(label.contains("45"), "rate-limited resend button must display remaining wait minutes, got: \(label)")
    }

    func testLocalizedWrongAndExpiredCodeMessagesAreDistinct() {
        let previous = AppLocalization.shared.preference
        defer { AppLocalization.shared.preference = previous }

        let wrong = "That verification code is incorrect. Check the 6-digit code and enter the newest code you received."
        let expired = "That verification code has expired. Enter the newest 6-digit code, or request a new code."
        let incomplete = "Apple verified the code, but did not finish opening the session. Sign in again to start a fresh session."

        AppLocalization.shared.preference = "zh-Hans"
        let zhWrong = SelfSigner.localizedErrorText(wrong)
        let zhExpired = SelfSigner.localizedErrorText(expired)
        let zhIncomplete = SelfSigner.localizedErrorText(incomplete)
        XCTAssertTrue(zhWrong.contains("验证码不对"), zhWrong)
        XCTAssertFalse(zhWrong.contains("已过期"), zhWrong)
        XCTAssertTrue(zhExpired.contains("已过期") && zhExpired.contains("最新"), zhExpired)
        XCTAssertTrue(zhIncomplete.contains("重新登录"), zhIncomplete)
        XCTAssertNotEqual(zhWrong, zhExpired)
        XCTAssertNotEqual(zhWrong, zhIncomplete)
    }

    func testIncompleteSessionAfterVerificationRequiresManualSignInAndBlocksTeamsAndRenewal() async {
        let fake = FakeSignerTransport(signedIn: true, needsCode: true, latestVersion: "99.0.0", latestBuild: "999")
        fake.finishError = SignerError(
            message: "Apple verified the code, but did not finish opening the session. Sign in again to start a fresh session.",
            code: "needs_person"
        )
        fake.finishClearsPendingAndRequiresReauth = true

        let signer = SelfSigner(transport: { req, prog in try await fake.send(req, prog) })
        signer.phone = { ["host": "10.7.0.1"] }
        await signer.reload()
        signer.presentCodeSheet()

        await signer.finishSignIn(code: "654321")
        await signer.loadTeams()
        signer.maintain()
        await settle()
        _ = await signer.checkLatest()

        XCTAssertEqual(fake.ops.filter { $0 == "teams" }.count, 0, "loadTeams must not run after keyless 409 verification")
        XCTAssertEqual(fake.ops.filter { $0 == "prepare" }.count, 0, "background renewal must not prepare after keyless 409 verification")
        XCTAssertFalse(signer.signedIn, "UI must not present account as signed in when manual re-login is required")
        XCTAssertFalse(signer.needsCodeSheet, "consumed verification code sheet must close")
        XCTAssertTrue(signer.lastError?.lowercased().contains("sign in again") == true)

        let relaunched = SelfSigner(transport: { req, prog in try await fake.send(req, prog) })
        relaunched.phone = { ["host": "10.7.0.1"] }
        await relaunched.reload()
        await relaunched.loadTeams()
        relaunched.maintain()
        await settle()

        XCTAssertFalse(relaunched.signedIn, "relaunched UI must still treat account as requiring manual sign-in")
        XCTAssertEqual(fake.ops.filter { $0 == "teams" }.count, 0)
        XCTAssertEqual(fake.ops.filter { $0 == "prepare" }.count, 0)

        await relaunched.signIn(appleID: "tester@example.com", password: "pw", keepPassword: true)
        XCTAssertTrue(relaunched.signedIn)
        XCTAssertEqual(fake.ops.filter { $0 == "teams" }.count, 1)
    }

    private func makeIsolatedSignerHome() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("poki-self-signer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    @discardableResult
    private func writePreparedFixture(
        in home: URL,
        kind: String,
        bundleID: String,
        teamID: String?,
        version: String = "99.0.0",
        build: String = "999"
    ) throws -> URL {
        let dir = home.appendingPathComponent("ready/\(kind)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ipa = dir.appendingPathComponent("Poki-signed.ipa")
        try Data("fake-ipa".utf8).write(to: ipa)
        var manifest: [String: Any] = [
            "kind": kind,
            "ipa": ipa.path,
            "bundle_id": bundleID,
            "version": version,
            "build": build,
            "tag": "app-\(version)",
            "team_name": "Test Team",
            "team_is_free": true,
            "profile_expires_at": Int64(Date().addingTimeInterval(7 * 86_400).timeIntervalSince1970),
            "prepared_at": Int64(Date().timeIntervalSince1970),
        ]
        if let teamID { manifest["team_id"] = teamID }
        let manifestURL = dir.appendingPathComponent("manifest.json")
        try JSONSerialization.data(withJSONObject: manifest).write(to: manifestURL)
        return manifestURL
    }

    func testLoadReadyDiscardsMismatchedBundleIDAndTeamIDCacheAndKeepsMatching() async throws {
        let home = try makeIsolatedSignerHome()
        let fake = FakeSignerTransport(
            signedIn: true,
            latestVersion: "99.0.0",
            latestBuild: "999",
            appleID: "alice@example.com",
            teamID: "TEAMA",
            preparedBundleID: "nz.zheha.poki.TEAMA",
            preparedTeamID: "TEAMA"
        )
        let signer = SelfSigner(
            transport: { req, prog in try await fake.send(req, prog) },
            homeURL: home,
            installedBundleID: "nz.zheha.poki.TEAMA"
        )
        await signer.reload()

        let wrongBundleManifest = try writePreparedFixture(
            in: home,
            kind: "update",
            bundleID: "nz.zheha.poki.TEAMB",
            teamID: "TEAMA"
        )
        let wrongTeamManifest = try writePreparedFixture(
            in: home,
            kind: "refresh",
            bundleID: "nz.zheha.poki.TEAMA",
            teamID: "TEAMB"
        )

        signer.loadReady()
        XCTAssertNil(signer.ready["update"], "loadReady must discard cached update signed for a different bundle id")
        XCTAssertNil(signer.ready["refresh"], "loadReady must discard cached refresh signed by a different team")
        XCTAssertFalse(FileManager.default.fileExists(atPath: wrongBundleManifest.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: wrongTeamManifest.path))

        let matchingManifest = try writePreparedFixture(
            in: home,
            kind: "update",
            bundleID: "nz.zheha.poki.TEAMA",
            teamID: "TEAMA"
        )
        signer.loadReady()
        XCTAssertEqual(signer.ready["update"]?.bundle_id, "nz.zheha.poki.TEAMA")
        XCTAssertEqual(signer.ready["update"]?.team_id, "TEAMA")
        XCTAssertTrue(FileManager.default.fileExists(atPath: matchingManifest.path))
    }

    func testInstallRejectsAndInvalidatesMismatchedBundleIDOrTeamIDCache() async throws {
        let home = try makeIsolatedSignerHome()
        let fake = FakeSignerTransport(
            signedIn: true,
            latestVersion: "99.0.0",
            latestBuild: "999",
            appleID: "bob@example.com",
            teamID: "TEAMB",
            preparedBundleID: "nz.zheha.poki.TEAMB",
            preparedTeamID: "TEAMB"
        )
        let signer = SelfSigner(
            transport: { req, prog in try await fake.send(req, prog) },
            homeURL: home,
            installedBundleID: "nz.zheha.poki.TEAMA"
        )
        signer.phone = { ["device_address": "10.7.0.1", "pairing_file": "/tmp/pairing.plist"] }
        signer.isIdle = { true }
        await signer.reload()

        let wrongBundleManifest = try writePreparedFixture(
            in: home,
            kind: "update",
            bundleID: "nz.zheha.poki.TEAMB",
            teamID: "TEAMB"
        )
        await signer.prepare(kind: "update")
        XCTAssertNil(signer.ready["update"], "prepare must refuse mismatched bundle_id before exposing cache")
        XCTAssertFalse(FileManager.default.fileExists(atPath: wrongBundleManifest.path))
        XCTAssertNotNil(signer.lastError)

        await signer.install()
        XCTAssertFalse(fake.ops.contains("install"), "install must refuse mismatched bundle_id before invoking installer")
        XCTAssertEqual(signer.installFinish, .idle)

        // Prepare a matching build under TEAMA, then switch active team to TEAMB during preflight before install executes.
        fake.statusValue["team_id"] = "TEAMA"
        fake.preparedBundleID = "nz.zheha.poki.TEAMA"
        fake.preparedTeamID = "TEAMA"
        await signer.reload()
        let wrongTeamManifest = try writePreparedFixture(
            in: home,
            kind: "update",
            bundleID: "nz.zheha.poki.TEAMA",
            teamID: "TEAMA"
        )
        await signer.prepare(kind: "update")
        XCTAssertNotNil(signer.ready["update"])

        fake.statusValue["team_id"] = "TEAMB"
        signer.ensurePhoneConnection = { _ in
            await signer.reload()
            return true
        }
        await signer.install()
        XCTAssertFalse(fake.ops.contains("install"), "install must refuse mismatched team_id before invoking installer")
        XCTAssertNil(signer.ready["update"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: wrongTeamManifest.path))
        XCTAssertNotNil(signer.lastError)
        XCTAssertEqual(signer.installFinish, .idle)
    }

    func testSignOutChooseTeamAndAccountSwitchInvalidateStaleReadyCache() async throws {
        let home = try makeIsolatedSignerHome()
        let fake = FakeSignerTransport(
            signedIn: true,
            latestVersion: "99.0.0",
            latestBuild: "999",
            appleID: "alice@example.com",
            teamID: "TEAMA",
            preparedBundleID: "nz.zheha.poki.TEAMA",
            preparedTeamID: "TEAMA"
        )
        let signer = SelfSigner(
            transport: { req, prog in try await fake.send(req, prog) },
            homeURL: home,
            installedBundleID: "nz.zheha.poki.TEAMA"
        )
        await signer.reload()

        // 1. signOut clears both disk and memory caches.
        let signOutManifest = try writePreparedFixture(
            in: home,
            kind: "update",
            bundleID: "nz.zheha.poki.TEAMA",
            teamID: "TEAMA"
        )
        signer.loadReady()
        XCTAssertNotNil(signer.ready["update"])
        await signer.signOut()
        XCTAssertNil(signer.ready["update"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: signOutManifest.path))

        // 2. choose(team:) prunes cache signed by the previous team.
        fake.statusValue["signed_in"] = true
        fake.statusValue["apple_id"] = "alice@example.com"
        fake.statusValue["team_id"] = "TEAMA"
        await signer.reload()
        let oldTeamManifest = try writePreparedFixture(
            in: home,
            kind: "update",
            bundleID: "nz.zheha.poki.TEAMA",
            teamID: "TEAMA"
        )
        signer.loadReady()
        XCTAssertNotNil(signer.ready["update"])
        await signer.choose(team: SelfSigner.Team(team_id: "TEAMB", name: "Team B", kind: "Individual", is_free: true))
        XCTAssertNil(signer.ready["update"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldTeamManifest.path))

        // 3. Switching to another Apple Account clears cached builds from the previous account.
        fake.statusValue["team_id"] = "TEAMA"
        await signer.reload()
        let previousAccountManifest = try writePreparedFixture(
            in: home,
            kind: "update",
            bundleID: "nz.zheha.poki.TEAMA",
            teamID: "TEAMA"
        )
        signer.loadReady()
        XCTAssertNotNil(signer.ready["update"])
        await signer.signIn(appleID: "bob@example.com", password: "pw", keepPassword: true)
        XCTAssertNil(signer.ready["update"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: previousAccountManifest.path))

        // 4. Completing 2FA sign-in as a different Apple Account also clears stale cache.
        let beforeFinishManifest = try writePreparedFixture(
            in: home,
            kind: "update",
            bundleID: "nz.zheha.poki.TEAMA",
            teamID: "TEAMA"
        )
        signer.loadReady()
        XCTAssertNotNil(signer.ready["update"])
        fake.statusValue["needs_code"] = true
        fake.pendingAppleID = "carol@example.com"
        await signer.reload()
        await signer.finishSignIn(code: "123456")
        XCTAssertNil(signer.ready["update"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: beforeFinishManifest.path))
    }

    func testDownloadAndInstallAfterAutoTeamSelectionPreservesAndInstallsMatchingBuild() async throws {
        try XCTSkipIf(true, "Ishoki never downloads Poki releases (SelfSigner.updateAvailable is false), so no update is prepared")
        // 1. First sign-in with single-team account (team_id starts nil): prepare auto-selects TEAMA.
        let home1 = try makeIsolatedSignerHome()
        let fake1 = FakeSignerTransport(
            signedIn: true,
            latestVersion: "99.0.0",
            latestBuild: "999",
            appleID: "alice@example.com",
            teamID: nil,
            preparedBundleID: "nz.zheha.poki.TEAMA",
            preparedTeamID: "TEAMA"
        )
        fake1.autoSelectTeamOnPrepare = "TEAMA"
        let signer1 = SelfSigner(
            transport: { req, prog in try await fake1.send(req, prog) },
            homeURL: home1,
            installedBundleID: "nz.zheha.poki.TEAMA"
        )
        signer1.phone = { ["device_address": "10.7.0.1", "pairing_file": "/tmp/pairing.plist"] }
        signer1.isIdle = { true }
        await signer1.reload()
        _ = await signer1.lookUp()
        let diskManifest1 = try writePreparedFixture(
            in: home1,
            kind: "update",
            bundleID: "nz.zheha.poki.TEAMA",
            teamID: "TEAMA"
        )
        fake1.installError = SignerError(message: "stop-at-install-transport", code: "device")

        await signer1.downloadAndInstallUpdate()
        XCTAssertEqual(signer1.status?.team_id, "TEAMA", "prepare must sync the auto-selected team into signer status")
        XCTAssertTrue(fake1.ops.contains("install"), "matching build prepared with auto-selected team must proceed to install")
        XCTAssertTrue(FileManager.default.fileExists(atPath: diskManifest1.path), "valid build must not be deleted as stale")

        // 2. Previously saved stale team TEAMB replaced by auto-selected valid team TEAMA during prepare.
        let home2 = try makeIsolatedSignerHome()
        let fake2 = FakeSignerTransport(
            signedIn: true,
            latestVersion: "99.0.0",
            latestBuild: "999",
            appleID: "alice@example.com",
            teamID: "TEAMB",
            preparedBundleID: "nz.zheha.poki.TEAMA",
            preparedTeamID: "TEAMA"
        )
        fake2.autoSelectTeamOnPrepare = "TEAMA"
        let signer2 = SelfSigner(
            transport: { req, prog in try await fake2.send(req, prog) },
            homeURL: home2,
            installedBundleID: "nz.zheha.poki.TEAMA"
        )
        signer2.phone = { ["device_address": "10.7.0.1", "pairing_file": "/tmp/pairing.plist"] }
        signer2.isIdle = { true }
        await signer2.reload()
        _ = await signer2.lookUp()
        let diskManifest2 = try writePreparedFixture(
            in: home2,
            kind: "update",
            bundleID: "nz.zheha.poki.TEAMA",
            teamID: "TEAMA"
        )
        fake2.installError = SignerError(message: "stop-at-install-transport", code: "device")

        await signer2.downloadAndInstallUpdate()
        XCTAssertEqual(signer2.status?.team_id, "TEAMA")
        XCTAssertTrue(fake2.ops.contains("install"), "re-selected valid team must be synced and allowed to install")
        XCTAssertTrue(FileManager.default.fileExists(atPath: diskManifest2.path))

        // 3. Account changes while prepare is running: result must be discarded and not installed.
        let home3 = try makeIsolatedSignerHome()
        let fake3 = FakeSignerTransport(
            signedIn: true,
            latestVersion: "99.0.0",
            latestBuild: "999",
            appleID: "alice@example.com",
            teamID: "TEAMA",
            preparedBundleID: "nz.zheha.poki.TEAMA",
            preparedTeamID: "TEAMA"
        )
        fake3.switchAppleIDOnPrepare = "bob@example.com"
        let signer3 = SelfSigner(
            transport: { req, prog in try await fake3.send(req, prog) },
            homeURL: home3,
            installedBundleID: "nz.zheha.poki.TEAMA"
        )
        signer3.phone = { ["device_address": "10.7.0.1", "pairing_file": "/tmp/pairing.plist"] }
        signer3.isIdle = { true }
        await signer3.reload()
        let diskManifest3 = try writePreparedFixture(
            in: home3,
            kind: "update",
            bundleID: "nz.zheha.poki.TEAMA",
            teamID: "TEAMA"
        )

        await signer3.prepare(kind: "update")
        XCTAssertNil(signer3.ready["update"], "build prepared across an account switch must not be exposed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: diskManifest3.path), "cross-account prepare artifact must be deleted")
        XCTAssertNotNil(signer3.lastError)
    }

    func testLoadReadyAndInstallDeferWhenStatusUnknownAndInvalidateWhenSignedOutOrTeamMissing() async throws {
        // 1. Unknown status (reload failed): defer exposing cache without deleting potentially valid disk files.
        let home1 = try makeIsolatedSignerHome()
        let fake1 = FakeSignerTransport(
            signedIn: true,
            latestVersion: "99.0.0",
            latestBuild: "999",
            appleID: "alice@example.com",
            teamID: "TEAMA",
            preparedBundleID: "nz.zheha.poki.TEAMA",
            preparedTeamID: "TEAMA"
        )
        fake1.statusError = SignerError(message: "temporary status read error", code: "io")
        let signer1 = SelfSigner(
            transport: { req, prog in try await fake1.send(req, prog) },
            homeURL: home1,
            installedBundleID: "nz.zheha.poki.TEAMA"
        )
        let deferredManifest = try writePreparedFixture(
            in: home1,
            kind: "update",
            bundleID: "nz.zheha.poki.TEAMA",
            teamID: "TEAMA"
        )
        await signer1.reload()
        XCTAssertNil(signer1.status)
        signer1.loadReady()
        XCTAssertNil(signer1.ready["update"], "cache must not be exposed before account status is loaded")
        XCTAssertTrue(FileManager.default.fileExists(atPath: deferredManifest.path), "unknown status must not delete potentially valid disk cache")

        fake1.statusError = nil
        await signer1.reload()
        signer1.loadReady()
        XCTAssertEqual(signer1.ready["update"]?.team_id, "TEAMA", "once status loads and matches, deferred disk cache becomes available")

        // 2. Confirmed signed-out state: invalidate both legacy manifests (with team_id and without team_id).
        let home2 = try makeIsolatedSignerHome()
        let fake2 = FakeSignerTransport(
            signedIn: false,
            latestVersion: "99.0.0",
            latestBuild: "999",
            appleID: "",
            teamID: nil,
            preparedBundleID: "nz.zheha.poki.TEAMA",
            preparedTeamID: nil
        )
        let signer2 = SelfSigner(
            transport: { req, prog in try await fake2.send(req, prog) },
            homeURL: home2,
            installedBundleID: "nz.zheha.poki.TEAMA"
        )
        await signer2.reload()
        let signedOutWithTeam = try writePreparedFixture(
            in: home2,
            kind: "update",
            bundleID: "nz.zheha.poki.TEAMA",
            teamID: "TEAMA"
        )
        let signedOutNoTeam = try writePreparedFixture(
            in: home2,
            kind: "refresh",
            bundleID: "nz.zheha.poki.TEAMA",
            teamID: nil
        )
        signer2.loadReady()
        XCTAssertNil(signer2.ready["update"], "signed-out state must reject cached update with old team_id")
        XCTAssertNil(signer2.ready["refresh"], "signed-out state must reject legacy cached refresh missing team_id")
        XCTAssertFalse(FileManager.default.fileExists(atPath: signedOutWithTeam.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: signedOutNoTeam.path))

        // 3. Signed in with no active team and legacy manifest missing team_id: must invalidate and refuse.
        let home3 = try makeIsolatedSignerHome()
        let fake3 = FakeSignerTransport(
            signedIn: true,
            latestVersion: "99.0.0",
            latestBuild: "999",
            appleID: "alice@example.com",
            teamID: nil,
            preparedBundleID: "nz.zheha.poki.TEAMA",
            preparedTeamID: nil
        )
        let signer3 = SelfSigner(
            transport: { req, prog in try await fake3.send(req, prog) },
            homeURL: home3,
            installedBundleID: "nz.zheha.poki.TEAMA"
        )
        await signer3.reload()
        let bothMissingTeam = try writePreparedFixture(
            in: home3,
            kind: "update",
            bundleID: "nz.zheha.poki.TEAMA",
            teamID: nil
        )
        signer3.loadReady()
        XCTAssertNil(signer3.ready["update"], "missing team_id on both account and manifest must be rejected")
        XCTAssertFalse(FileManager.default.fileExists(atPath: bothMissingTeam.path))
    }

    func testStatusRefreshFailureAfterPrepareDefersWithoutDeletingValidOrAllowingCrossAccountInstall() async throws {
        try XCTSkipIf(true, "Ishoki never downloads Poki releases (SelfSigner.updateAvailable is false), so no update is prepared")
        // 1. Existing stale status (team_id = TEAMB) + auto-selected TEAMA during prepare, then post-prepare status refresh fails:
        //    must defer without deleting the newly prepared valid disk build or proceeding to install.
        let home1 = try makeIsolatedSignerHome()
        let fake1 = FakeSignerTransport(
            signedIn: true,
            latestVersion: "99.0.0",
            latestBuild: "999",
            appleID: "alice@example.com",
            teamID: "TEAMB",
            preparedBundleID: "nz.zheha.poki.TEAMA",
            preparedTeamID: "TEAMA"
        )
        fake1.autoSelectTeamOnPrepare = "TEAMA"
        fake1.failStatusAfterPrepare = SignerError(message: "transient status failure", code: "io")
        let signer1 = SelfSigner(
            transport: { req, prog in try await fake1.send(req, prog) },
            homeURL: home1,
            installedBundleID: "nz.zheha.poki.TEAMA"
        )
        signer1.phone = { ["device_address": "10.7.0.1", "pairing_file": "/tmp/pairing.plist"] }
        signer1.isIdle = { true }
        await signer1.reload()
        _ = await signer1.lookUp()
        let validDiskManifest = try writePreparedFixture(
            in: home1,
            kind: "update",
            bundleID: "nz.zheha.poki.TEAMA",
            teamID: "TEAMA"
        )

        await signer1.downloadAndInstallUpdate()
        XCTAssertNil(signer1.ready["update"], "status refresh failure after prepare must defer exposing the build")
        XCTAssertFalse(fake1.ops.contains("install"), "status refresh failure after prepare must not install")
        XCTAssertTrue(FileManager.default.fileExists(atPath: validDiskManifest.path), "status refresh failure must not delete a potentially valid prepared build on disk")
        XCTAssertNotNil(signer1.lastError)

        // Once status recovers, the preserved build loads and matches TEAMA.
        fake1.statusError = nil
        await signer1.reload()
        signer1.loadReady()
        XCTAssertEqual(signer1.ready["update"]?.team_id, "TEAMA")

        // 2. Existing matching status (alice / TEAMA), account switches during prepare, and post-prepare status refresh fails:
        //    must NOT fall back to pre-prepare status and proceed to install.
        let home2 = try makeIsolatedSignerHome()
        let fake2 = FakeSignerTransport(
            signedIn: true,
            latestVersion: "99.0.0",
            latestBuild: "999",
            appleID: "alice@example.com",
            teamID: "TEAMA",
            preparedBundleID: "nz.zheha.poki.TEAMA",
            preparedTeamID: "TEAMA"
        )
        fake2.switchAppleIDOnPrepare = "bob@example.com"
        fake2.failStatusAfterPrepare = SignerError(message: "transient status failure", code: "io")
        let signer2 = SelfSigner(
            transport: { req, prog in try await fake2.send(req, prog) },
            homeURL: home2,
            installedBundleID: "nz.zheha.poki.TEAMA"
        )
        signer2.phone = { ["device_address": "10.7.0.1", "pairing_file": "/tmp/pairing.plist"] }
        signer2.isIdle = { true }
        await signer2.reload()
        _ = await signer2.lookUp()
        fake2.installError = SignerError(message: "must-not-reach-install", code: "device")

        await signer2.downloadAndInstallUpdate()
        XCTAssertNil(signer2.ready["update"], "cross-account prepare with failed status refresh must not expose build using stale status")
        XCTAssertFalse(fake2.ops.contains("install"), "cross-account prepare with failed status refresh must not proceed to install")
        XCTAssertNotNil(signer2.lastError)

        // 3. Backend request_mismatch rejects install without deleting a valid disk cache, while keeping signer idle.
        let home3 = try makeIsolatedSignerHome()
        let fake3 = FakeSignerTransport(
            signedIn: true,
            latestVersion: "99.0.0",
            latestBuild: "999",
            appleID: "alice@example.com",
            teamID: "TEAMA",
            preparedBundleID: "nz.zheha.poki.TEAMA",
            preparedTeamID: "TEAMA"
        )
        let signer3 = SelfSigner(
            transport: { req, prog in try await fake3.send(req, prog) },
            homeURL: home3,
            installedBundleID: "nz.zheha.poki.TEAMA"
        )
        signer3.phone = { ["device_address": "10.7.0.1", "pairing_file": "/tmp/pairing.plist"] }
        signer3.isIdle = { true }
        await signer3.reload()
        let preservedManifest = try writePreparedFixture(
            in: home3,
            kind: "update",
            bundleID: "nz.zheha.poki.TEAMA",
            teamID: "TEAMA"
        )
        signer3.loadReady()
        fake3.installError = SignerError(message: "request team conflict", code: "request_mismatch")

        await signer3.install()
        XCTAssertTrue(FileManager.default.fileExists(atPath: preservedManifest.path), "request_mismatch must not delete a valid disk cache")
        XCTAssertEqual(signer3.installFinish, .idle)
        XCTAssertNotNil(signer3.lastError)
    }
}
