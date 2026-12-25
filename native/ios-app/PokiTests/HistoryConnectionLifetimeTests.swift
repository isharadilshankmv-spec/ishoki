import Darwin
import Foundation
import XCTest
@testable import Poki

final class HistoryConnectionLifetimeTests: XCTestCase {
    private func handles(for path: String) -> Int {
        var found = 0
        for fd in 0..<getdtablesize() {
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            let result = buffer.withUnsafeMutableBufferPointer { fcntl(fd, F_GETPATH, $0.baseAddress!) }
            if result == 0 && String(cString: buffer) == path { found += 1 }
        }
        return found
    }

    func testReleasingAnIdleStoreClosesItsDatabaseWithoutExplicitClose() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var store: HistoryStore? = HistoryStore(folder: folder)
        weak var weakStore = store
        store!.add(at: Date(), app: "com.example.fixture", title: "Fixture", text: "Text")
        let size = await store!.size()
        XCTAssertEqual(size.entries, 1)
        let path = folder.appendingPathComponent("history.sqlite").resolvingSymlinksInPath().path
        XCTAssertGreaterThan(handles(for: path), 0)
        store = nil
        for _ in 0..<30 {
            if weakStore == nil && handles(for: path) == 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(weakStore)
        XCTAssertEqual(handles(for: path), 0, "A released temporary store must not leak its SQLite connection")
    }
}
