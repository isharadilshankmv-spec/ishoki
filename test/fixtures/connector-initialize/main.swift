import Foundation

final class InitializeStub: URLProtocol, @unchecked Sendable {
    static var body = Data()
    static var contentType = "application/json"
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": Self.contentType])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
@main struct Check {
    @MainActor static func main() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [InitializeStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        for body in ["<html>OK</html>", "{}", #"{"jsonrpc":"2.0","id":1,"error":{"code":-32600,"message":"Bad initialize"}}"#] {
            InitializeStub.body = Data(body.utf8)
            do {
                _ = try await ConnectorProbe.run(URL(string: "https://fixture.invalid/mcp")!, session: session) { _, _ in }
                preconditionFailure("An HTTP 200 without MCP server info passed: \(body)")
            } catch ConnectorProbe.Failure.notMCP(200) {} catch { preconditionFailure("Wrong error: \(error)") }
        }
        let reply = #"{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-06-18","capabilities":{},"serverInfo":{"name":"Fixture"}}}"#
        let validReplies: [(String, String)] = [
            ("application/json", reply),
            ("text/event-stream", "event: message\ndata: \(reply)\n\n"),
            ("text/event-stream", "event: message\r\ndata: \(reply)\r\n\r\n"),
            ("text/event-stream", "data: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/message\"}\n\ndata: \(reply)\n\n"),
            ("text/event-stream", "data: {\n" + #"data: "jsonrpc":"2.0","id":1,"result":{"serverInfo":{"name":"Fixture"}}}"# + "\n\n"),
            ("application/json", #"{"result":{"serverInfo":{"name":"Fixture","title":" "}}}"#),
        ]
        for (contentType, body) in validReplies {
            InitializeStub.body = Data(body.utf8)
            InitializeStub.contentType = contentType
            var steps: [ConnectorProbe.Step] = []
            let probe = try await ConnectorProbe.run(URL(string: "https://fixture.invalid/mcp")!, session: session) { step, _ in steps.append(step) }
            precondition(probe.serverName == "Fixture", "Valid response lost its server name")
            precondition(steps == [.server, .signInSettings, .provider], "Valid response did not complete detection")
        }
        print("PASS: connector-initialize")
    }
}
