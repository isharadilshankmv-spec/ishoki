import Foundation
import XCTest
@testable import Poki

@MainActor
final class CodexRPCCancellationTests: XCTestCase {
    func testCancelledPrepareDoesNotWaitForRuntimeResponse() async throws {
        let requested = expectation(description: "Account request sent")
        var receive: (@MainActor (String) -> Void)?
        var replyNormally = false
        var oldRequestID: Int?
        let voice = CodexVoice(startBridge: { _, callback in
            receive = callback
            return true
        }, sendBridge: { text in
            let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
            guard let method = object?["method"] as? String, let id = object?["id"] as? Int else { return false }
            if !replyNormally {
                oldRequestID = id
                requested.fulfill()
            } else {
                let result: [String: Any] = method == "account/read"
                    ? ["account": ["type": "chatgpt"]] : ["thread": ["id": "fresh-thread"]]
                let data = try? JSONSerialization.data(withJSONObject: ["id": id, "result": result])
                if let data { Task { @MainActor in receive?(String(decoding: data, as: UTF8.self)) } }
            }
            return true
        }, prepareStorage: { .empty })
        defer { voice.stop() }
        let preparing = Task { () -> Bool in
            do {
                try await voice.prepare(onEvent: { _, _ in }, onTool: { _, _ in ("", false, nil) })
                return false
            } catch is CancellationError {
                return true
            } catch {
                return false
            }
        }
        await fulfillment(of: [requested], timeout: 2)
        var fallbackFired = false
        let fallback = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            fallbackFired = true
            receive?(#"{"method":"poki/runtime/closed","params":{}}"#)
        }
        defer { fallback.cancel() }
        preparing.cancel()
        let cancelled = await preparing.value
        XCTAssertTrue(cancelled, "Cancelling prepare must propagate CancellationError")
        XCTAssertFalse(fallbackFired, "Cancellation must release the RPC waiter before a runtime event arrives")
        fallback.cancel()
        replyNormally = true
        if let oldRequestID {
            receive?("{\"id\":\(oldRequestID),\"result\":{\"account\":{\"type\":\"chatgpt\"}}}")
        }
        try await voice.prepare(onEvent: { _, _ in }, onTool: { _, _ in ("", false, nil) })
    }
    func testAlreadyCancelledPrepareSendsNoRPC() async throws {
        var sent = 0
        let voice = CodexVoice(startBridge: { _, _ in true }, sendBridge: { _ in
            sent += 1
            return true
        }, prepareStorage: { .empty })
        defer { voice.stop() }
        let preparing = Task { () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                try await voice.prepare(onEvent: { _, _ in }, onTool: { _, _ in ("", false, nil) })
                return false
            } catch is CancellationError { return true }
            catch { return false }
        }
        let cancelled = await preparing.value
        XCTAssertTrue(cancelled)
        XCTAssertEqual(sent, 0)
    }

}
