import XCTest
@testable import Poki

@MainActor
final class BacktapeDownloadFileTests: XCTestCase {
    private func files(_ body: (URL, URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let temporary = folder.appendingPathComponent("completed-transfer")
        let target = folder.appendingPathComponent("model-file")
        try Data([8, 9, 10]).write(to: temporary)
        try await body(temporary, target)
    }

    func testCancelledCompletedTransferIsRemovedAndExistingModelSurvives() async throws {
        try await files { temporary, target in
            let existing = Data([1, 2, 3])
            try existing.write(to: target)
            let task = Task { @MainActor in
                XCTAssertThrowsError(try BacktapeModel.installDownload(temporary, at: target, bytes: 3, status: 200, current: true)) {
                    XCTAssertTrue($0 is CancellationError)
                }
            }
            task.cancel()
            try await task.value
            XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
            XCTAssertEqual(try Data(contentsOf: target), existing)
        }
    }

    func testStaleCompletedTransferIsRemovedAndExistingModelSurvives() async throws {
        try await files { temporary, target in
            let existing = Data([1, 2, 3])
            try existing.write(to: target)
            XCTAssertThrowsError(try BacktapeModel.installDownload(temporary, at: target, bytes: 3, status: 200, current: false)) {
                XCTAssertTrue($0 is CancellationError)
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
            XCTAssertEqual(try Data(contentsOf: target), existing)
        }
    }

    func testCurrentValidTransferMovesToModelFile() async throws {
        try await files { temporary, target in
            try BacktapeModel.installDownload(temporary, at: target, bytes: 3, status: 200, current: true)
            XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
            XCTAssertEqual(try Data(contentsOf: target), Data([8, 9, 10]))
        }
    }

    func testFailedMoveRemovesTransferWithoutOverwritingModelFile() async throws {
        try await files { temporary, target in
            let existing = Data([1, 2, 3])
            try existing.write(to: target)
            XCTAssertThrowsError(try BacktapeModel.installDownload(temporary, at: target, bytes: 3, status: 200, current: true))
            XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
            XCTAssertEqual(try Data(contentsOf: target), existing)
        }
    }

    func testInvalidTransferIsRemovedWithoutCreatingModelFile() async throws {
        try await files { temporary, target in
            XCTAssertThrowsError(try BacktapeModel.installDownload(temporary, at: target, bytes: 4, status: 200, current: true))
            XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        }
    }
}
