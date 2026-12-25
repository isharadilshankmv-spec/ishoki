import XCTest
@testable import PokiCore

final class DeciderDeadlineTests: XCTestCase {
    private static let reply = Data(#"{"answers":{"ready":{"type":"choice","choice":"yes","confidence":1}}}"#.utf8)
    private static let question = DecisionQuestion(id: "ready", instructions: "Ready?", kind: .choice([("yes", "Ready")]))

    func testTheDeadlineIncludesCredentialRefreshAndDoesNotPostAfterALateToken() async {
        await checkHeldToken(cancel: false)
    }

    func testCancellationDuringCredentialRefreshDoesNotWaitForOrPostTheLateToken() async {
        await checkHeldToken(cancel: true)
    }

    func testAnAlreadyCancelledCallerDoesNotRefreshOrPost() async {
        let refreshes = LockedBox(0), posts = LockedBox(0)
        let decider = SystemOneDecider(url: URL(string: "https://decision.example.invalid")!, model: "fixture", token: "", tokenSource: {
            refreshes.update { $0 += 1 }
            return Task.isCancelled ? nil : "fixture-token"
        }, send: { _ in
            posts.update { $0 += 1 }
            return (200, Self.reply)
        })
        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                _ = try await decider.decide(state: "fixture", questions: [Self.question], timeout: 0.3)
                return false
            } catch is CancellationError { return true }
              catch { return false }
        }.value
        XCTAssertTrue(cancelled)
        XCTAssertEqual(refreshes.value, 0)
        XCTAssertEqual(posts.value, 0)
    }

    private func checkHeldToken(cancel: Bool) async {
        let token = LockedBox<CheckedContinuation<String?, Never>?>(nil)
        let result = LockedBox<String?>(nil)
        let posts = LockedBox(0)
        let decider = SystemOneDecider(url: URL(string: "https://decision.example.invalid")!, model: "fixture", token: "", tokenSource: {
            await withCheckedContinuation { continuation in token.value = continuation }
        }, send: { _ in
            posts.update { $0 += 1 }
            return (200, Self.reply)
        })
        let run = Task {
            do {
                _ = try await decider.decide(state: "fixture", questions: [Self.question], timeout: 0.3)
                result.value = "answered"
            } catch is CancellationError { result.value = "cancelled" }
              catch is DeadlineExceeded { result.value = "deadline" }
              catch { result.value = "unexpected: \(error)" }
        }
        let refreshing = await eventually { token.value != nil }
        XCTAssertTrue(refreshing)
        if cancel { run.cancel() }
        let finishedBeforeToken = await eventually(1) { result.value != nil }
        let earlyResult = result.value
        // Always release our fake refresh, including on the unpatched implementation.
        token.update { value in let saved = value; value = nil; return saved }?.resume(returning: "fixture-token")
        await run.value
        XCTAssertTrue(finishedBeforeToken, "the call waited for the token instead of respecting its deadline/cancellation")
        XCTAssertEqual(earlyResult, cancel ? "cancelled" : "deadline")
        XCTAssertEqual(posts.value, 0, "a timed-out or cancelled decision posted after its token arrived")
    }

    func testRefreshAndHTTPShareOneDeadlineBudget() async {
        let decider = SystemOneDecider(url: URL(string: "https://decision.example.invalid")!, model: "fixture", token: "", tokenSource: {
            try? await Task.sleep(for: .milliseconds(200))
            return "fixture-token"
        }, send: { _ in
            try await Task.sleep(for: .milliseconds(200))
            return (200, Self.reply)
        })
        do {
            _ = try await decider.decide(state: "fixture", questions: [Self.question], timeout: 0.3)
            XCTFail("credential refresh and HTTP each received a separate budget")
        } catch is DeadlineExceeded {
            // The combined work exceeds the one decision budget.
        } catch { XCTFail("unexpected error: \(error)") }
    }
}
