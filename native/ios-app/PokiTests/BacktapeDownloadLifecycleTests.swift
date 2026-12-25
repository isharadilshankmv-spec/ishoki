import XCTest
@testable import Poki

@MainActor
final class BacktapeDownloadLifecycleTests: XCTestCase {
    private final class Fetches {
        var pending: [CheckedContinuation<Void, Error>?] = []
        var finished = 0
        func fetch() async throws {
            defer { finished += 1 }
            try await withCheckedThrowingContinuation { pending.append($0) }
        }
        func waitForRequests(_ count: Int) async throws {
            try await wait { self.pending.count >= count }
            XCTAssertEqual(pending.count, count)
        }
        func waitForFinished(_ count: Int) async throws {
            try await wait { self.finished >= count }
            XCTAssertEqual(finished, count)
        }
        private func wait(_ ready: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while !ready(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
            guard ready() else { throw NSError(domain: "BacktapeDownloadTestTimeout", code: 1) }
        }
        func finish(_ index: Int, error: Error? = nil) {
            let continuation = pending[index]
            pending[index] = nil
            if let error { continuation?.resume(throwing: error) }
            else { continuation?.resume() }
        }
        func finishAll() { for i in pending.indices { finish(i, error: CancellationError()) } }
    }

    private func settle() async { for _ in 0..<20 { await Task.yield() } }

    private func withModel(_ body: (BacktapeModel, Fetches, () -> Int) async throws -> Void) async throws {
        let suite = "backtape-download-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fetches = Fetches()
        var completed = 0
        let choice = BacktapeModel.Choice(id: "fixture", name: "Fixture", repo: "unused", revision: "fixture",
                                          files: ["part"], sizes: [1])
        let model = BacktapeModel(choice: choice, defaults: defaults, directory: folder, downloadSupported: { true },
                                 downloadFiles: { try await fetches.fetch() }, downloadFinished: { completed += 1 })
        defer {
            model.remove()
            fetches.finishAll()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        try await body(model, fetches, { completed })
    }

    func testRemovedDownloadCannotPublishReadyAfterReturningSuccess() async throws {
        try await withModel { model, fetches, completed in
            model.download()
            try await fetches.waitForRequests(1)
            model.remove()
            fetches.finish(0)
            try await fetches.waitForFinished(1)
            XCTAssertEqual(fetches.finished, 1)
            XCTAssertEqual(model.state, .missing)
            XCTAssertEqual(model.kept, 0)
            XCTAssertEqual(completed(), 0)
        }
    }

    func testOldCancellationDoesNotClearReplacementDownload() async throws {
        try await withModel { model, fetches, completed in
            model.download()
            try await fetches.waitForRequests(1)
            model.remove()
            model.download()
            try await fetches.waitForRequests(2)
            fetches.finish(0, error: CancellationError())
            try await fetches.waitForFinished(1)
            XCTAssertEqual(fetches.finished, 1)
            guard case .downloading = model.state else { return XCTFail("The replacement must remain in progress") }
            model.download()
            await settle()
            XCTAssertEqual(fetches.pending.count, 2, "The old completion must not release the new job's slot")
            fetches.finish(1)
            try await fetches.waitForFinished(2)
            XCTAssertEqual(model.state, .ready)
            XCTAssertEqual(completed(), 1)
        }
    }

    func testSwitchAwayAndBackStillRejectsOldDownload() async throws {
        try await withModel { model, fetches, completed in
            let original = model.choice
            model.download()
            try await fetches.waitForRequests(1)
            model.choice = BacktapeModel.choices.first { $0.id != original.id }!
            model.choice = original
            fetches.finish(0)
            try await fetches.waitForFinished(1)
            XCTAssertEqual(model.state, .missing)
            XCTAssertEqual(model.kept, 0)
            XCTAssertEqual(completed(), 0)
        }
    }

    func testCurrentCancellationStillAllowsResumingDownload() async throws {
        try await withModel { model, fetches, completed in
            model.download()
            try await fetches.waitForRequests(1)
            model.cancel()
            fetches.finish(0, error: CancellationError())
            try await fetches.waitForFinished(1)
            XCTAssertEqual(model.state, .missing)
            model.download()
            try await fetches.waitForRequests(2)
            fetches.finish(1)
            try await fetches.waitForFinished(2)
            XCTAssertEqual(model.state, .ready)
            XCTAssertEqual(completed(), 1)
        }
    }

    func testCurrentDownloadStillPublishesReady() async throws {
        try await withModel { model, fetches, completed in
            model.download()
            try await fetches.waitForRequests(1)
            fetches.finish(0)
            try await fetches.waitForFinished(1)
            XCTAssertEqual(model.state, .ready)
            XCTAssertEqual(model.kept, 1)
            XCTAssertEqual(completed(), 1)
        }
    }
}
