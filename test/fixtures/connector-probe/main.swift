import Foundation

@main struct Check {
    static func main() {
        let response = #"{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-06-18","capabilities":{},"serverInfo":{"name":"Fixture"}}}"#
        let blankTitle = response.replacingOccurrences(of: "\"name\":\"Fixture\"", with: "\"name\":\"Fixture\",\"title\":\" \"")
        let cases = [response, blankTitle,
            "event: message\ndata: \(response)\n\n",
            "event: message\r\ndata: \(response)\r\n\r\n",
            "data: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\"}\n\ndata: \(response)\n\n",
            "data: {\n" + #"data: "jsonrpc":"2.0","id":1,"result":{"serverInfo":{"name":"Fixture"}}}"# + "\n\n"]
        for text in cases {
            precondition(ConnectorProbe.serverName(fromInitialize: Data(text.utf8)) == "Fixture", "Initialize response not found: \(text)")
        }
        print("PASS: connector-probe")
    }
}
