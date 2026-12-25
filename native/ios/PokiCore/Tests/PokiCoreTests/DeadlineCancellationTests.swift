import XCTest
@testable import PokiCore

final class DeadlineCancellationTests: XCTestCase {
    func testPreCancelledDeadlineDoesNotStartWork() async {
        let calls = LockedBox(0)
        let task = Task { () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                _ = try await withDeadline(0.05, "fixture") { calls.update { $0 += 1 }; return 1 }
                return false
            } catch is CancellationError { return true } catch { return false }
        }
        let cancelled = await task.value
        XCTAssertTrue(cancelled)
        XCTAssertEqual(calls.value, 0)
    }
    func testCancellationAfterWorkStartsStillUnblocksTheCaller() async {
        let (started, signal) = AsyncStream<Void>.makeStream()
        let task = Task { try await withDeadline(5, "fixture") {
            signal.yield(())
            signal.finish()
            try await Task.sleep(nanoseconds: 5_000_000_000)
            return 1
        } }
        for await _ in started { break }
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled deadline returned a result") }
        catch is CancellationError {} catch { XCTFail("\(error)") }
    }
}
