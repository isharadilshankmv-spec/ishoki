import XCTest
@testable import PokiCore

final class RelayRequestOwnershipTests: XCTestCase {
    func testAnOldConnectionCannotRemoveANewConnectionsRequestWithTheSameID() async throws {
        let host = FakeHost(), sockets = FakeSockets()
        let pending = LockedBox<[String: CheckedContinuation<Void, Never>]>([:])
        let undelivered = LockedBox<[String]>([])
        let relay = RelayClient(baseURL: testRelay.phoneURL, host: host, factory: sockets, handler: { request in
            await withCheckedContinuation { continuation in
                pending.update { $0[request.body] = continuation }
            }
            return RelayResponse(id: request.id, status: 200, headers: [:], body: request.body)
        }, emit: { _ in })
        relay.maxBackoff = 0.01
        relay.undelivered = { request, _ in undelivered.update { $0.append(request.body) } }
        defer {
            relay.stop()
            pending.update { waits in
                waits.values.forEach { $0.resume() }
                waits.removeAll()
            }
        }
        func ready(_ index: Int) async throws -> FakeSocket {
            let connected = await eventually { sockets.sockets.value.count > index }
            _ = try XCTUnwrap(connected ? true : nil, "no connection")
            let socket = sockets.sockets.value[index]
            socket.push((["t": "challenge", "nonce": .string(Data(repeating: 1, count: 32).base64EncodedString())] as JSON).serialized())
            let hello = await eventually { socket.sent.contains { $0.contains("\"t\":\"hello\"") } }
            XCTAssertTrue(hello)
            socket.push((["t": "ready", "max_body": 4_194_304] as JSON).serialized())
            return socket
        }
        func request(_ body: String) -> String {
            (["t": "req", "id": "reused", "body": .string(body)] as JSON).serialized()
        }
        relay.start()
        let old = try await ready(0)
        old.push(request("old"))
        let oldStarted = await eventually { pending.value["old"] != nil }
        XCTAssertTrue(oldStarted)
        old.close(code: 1006, reason: "reconnect")
        let current = try await ready(1)
        current.push(request("new"))
        let newStarted = await eventually { pending.value["new"] != nil }
        XCTAssertTrue(newStarted)
        pending.update { $0.removeValue(forKey: "old") }?.resume()
        // Either route acknowledges that the old worker has finished its completion bookkeeping.
        let oldFinished = await eventually { undelivered.value.contains("old") || old.sentLate.contains { (try? JSON.parse($0))?["t"]?.string == "res" } }
        XCTAssertTrue(oldFinished)
        pending.update { $0.removeValue(forKey: "new") }?.resume()
        let answered = await eventually {
            current.sent.contains { (try? JSON.parse($0))?["body"]?.string == "new" }
        }
        XCTAssertTrue(answered, "the old completion removed the new connection's pending response")
        XCTAssertEqual(undelivered.value, ["old"])
        let lateResponses = old.sentLate.filter { (try? JSON.parse($0))?["t"]?.string == "res" }
        XCTAssertTrue(lateResponses.isEmpty, "an answer was attempted on the old closed connection")
    }
}
