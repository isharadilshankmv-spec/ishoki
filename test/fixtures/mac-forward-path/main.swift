import Foundation

@main struct Check {
    static func main() {
        for path in ["/tenant%2Fname/mcp", "/tenant%252Fname/mcp", "/tenant%3Fname/mcp", "/tenant%2Fname/mcp///"] {
            let endpoint = MacForwardEndpoint(string: "https://example.com" + path)!
            let actual = URLComponents(url: endpoint.mcpURL, resolvingAgainstBaseURL: false)!.percentEncodedPath
            precondition(actual == path.trimmingCharacters(in: CharacterSet(charactersIn: "/" )).withLeadingSlash, "Escaped path changed: \(actual)")
        }
        precondition(MacForwardEndpoint(string: "https://example.com/")!.mcpURL.path == "/mcp")
        print("PASS: mac-forward-path")
    }
}
private extension String { var withLeadingSlash: String { "/" + self } }
