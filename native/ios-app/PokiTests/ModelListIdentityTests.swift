import Foundation
import XCTest
@testable import Poki

@MainActor
final class ModelListIdentityTests: XCTestCase {
    func testAnOldChatGPTListCannotReplaceTheNewAccountsList() async throws {
        try await checkObsoleteList(signOut: false)
    }

    func testAChatGPTListCannotReappearAfterSignOut() async throws {
        try await checkObsoleteList(signOut: true)
    }

    func testAnUnchangedChatGPTAccountCanSaveItsList() async throws {
        let fixture = try IsolatedTestStorage(prefix: "model-list-current")
        defer { try? fixture.tearDown() }
        try seed("current", in: fixture)
        let started = expectation(description: "model list requested")
        HeldModelListProtocol.install { started.fulfill() }
        defer { HeldModelListProtocol.uninstall() }
        let refresh = Task { try await ModelCatalog.refresh(.chatgpt, storage: fixture.storage) }
        await fulfillment(of: [started], timeout: 3)
        HeldModelListProtocol.reply(model: "gpt-current-fixture")
        let count = try await refresh.value
        XCTAssertEqual(count, 1)
        XCTAssertEqual(fixture.defaults.stringArray(forKey: "models.listed.chatgpt"), ["gpt-current-fixture"])
    }

    private func checkObsoleteList(signOut: Bool) async throws {
        let fixture = try IsolatedTestStorage(prefix: "model-list-obsolete")
        defer { try? fixture.tearDown() }
        try seed("old", in: fixture)
        let started = expectation(description: "old model list requested")
        HeldModelListProtocol.install { started.fulfill() }
        defer { HeldModelListProtocol.uninstall() }
        let refresh = Task { try await ModelCatalog.refresh(.chatgpt, storage: fixture.storage) }
        await fulfillment(of: [started], timeout: 3)
        if signOut {
            try TestKeychain.deleteAll(in: fixture.codexService)
        } else {
            try seed("new", in: fixture)
        }
        let current = ["gpt-new-fixture"]
        fixture.defaults.set(current, forKey: "models.listed.chatgpt")
        fixture.defaults.set(123.0, forKey: "models.listedAt.chatgpt")
        HeldModelListProtocol.reply(model: "gpt-old-fixture")
        do {
            _ = try await refresh.value
            XCTFail("an obsolete account response was accepted")
        } catch is CancellationError {
            // An account change is cancellation, not a discovery failure.
        } catch { XCTFail("unexpected error: \(error)") }
        XCTAssertEqual(fixture.defaults.stringArray(forKey: "models.listed.chatgpt"), current)
        XCTAssertEqual(fixture.defaults.double(forKey: "models.listedAt.chatgpt"), 123.0)
    }

    private func seed(_ account: String, in fixture: IsolatedTestStorage) throws {
        let token = try TestKeychain.makeJWT(payload: [
            "exp": Int(Date().addingTimeInterval(3600).timeIntervalSince1970),
            "https://api.openai.com/auth": ["chatgpt_account_id": "fixture-" + account],
        ])
        try fixture.seedCodexCredential(accessToken: token)
    }
}

private final class HeldModelListProtocol: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var pending: HeldModelListProtocol?
    nonisolated(unsafe) private static var onRequest: (@Sendable () -> Void)?

    static func install(onRequest: @escaping @Sendable () -> Void) {
        lock.withLock { Self.onRequest = onRequest; pending = nil }
        URLProtocol.registerClass(Self.self)
    }

    static func uninstall() {
        URLProtocol.unregisterClass(Self.self)
        let held = lock.withLock { () -> HeldModelListProtocol? in
            defer { pending = nil; onRequest = nil }
            return pending
        }
        if let held { held.client?.urlProtocol(held, didFailWithError: URLError(.cancelled)) }
    }

    static func reply(model: String) {
        guard let held = lock.withLock({ () -> HeldModelListProtocol? in
            defer { pending = nil }
            return pending
        }), let url = held.request.url,
           let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                          headerFields: ["Content-Type": "application/json"]) else { return }
        guard let body = try? JSONSerialization.data(withJSONObject: ["models": [["slug": model, "visibility": "list"]]]) else { return }
        held.client?.urlProtocol(held, didReceive: response, cacheStoragePolicy: .notAllowed)
        held.client?.urlProtocol(held, didLoad: body)
        held.client?.urlProtocolDidFinishLoading(held)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "chatgpt.com" && request.url?.path == "/backend-api/codex/models"
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let notify = Self.lock.withLock { Self.pending = self; return Self.onRequest }
        notify?()
    }
    override func stopLoading() {
        Self.lock.withLock { if Self.pending === self { Self.pending = nil } }
    }
}
