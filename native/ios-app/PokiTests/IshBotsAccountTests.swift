import Foundation
import XCTest
@testable import Poki

final class IshBotsAccountTests: XCTestCase {
    func testServerAddressIsReadAsItsOrigin() {
        XCTAssertEqual(IshBotsAccount.server(from: " bots.example.ts.net:10000/ "), "https://bots.example.ts.net:10000")
        XCTAssertEqual(IshBotsAccount.server(from: "https://Bots.Example.ts.net:10000/api?x=1"), "https://bots.example.ts.net:10000")
        XCTAssertEqual(IshBotsAccount.server(from: "https://bots.example.com"), "https://bots.example.com:443")
        XCTAssertEqual(IshBotsAccount.server(from: "http://192.0.2.9:3100"), "http://192.0.2.9:3100")
        XCTAssertNil(IshBotsAccount.server(from: ""))
        XCTAssertNil(IshBotsAccount.server(from: "ftp://bots.example.com"))
        XCTAssertNil(IshBotsAccount.server(from: "https://someone:secret@bots.example.com"))
    }

    func testOriginWritesTheDefaultPort() throws {
        XCTAssertEqual(IshBotsAccount.origin(of: try XCTUnwrap(URL(string: "https://a.example/ishoki/v1/models"))), "https://a.example:443")
        XCTAssertEqual(IshBotsAccount.origin(of: try XCTUnwrap(URL(string: "https://a.example:443/x"))), "https://a.example:443")
        XCTAssertNotEqual(IshBotsAccount.origin(of: try XCTUnwrap(URL(string: "https://a.example:10000/x"))), "https://a.example:443")
    }

    private func response(_ headers: [String: String]) throws -> HTTPURLResponse {
        try XCTUnwrap(HTTPURLResponse(url: try XCTUnwrap(URL(string: "https://bots.example:10000/api/auth/sign-in/email")),
                                      statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers))
    }

    func testTheSessionComesFromTheBearerHeaderFirst() throws {
        let body = Data(#"{"token":"raw-token","user":{"id":"u"}}"#.utf8)
        let answer = try response(["set-auth-token": "abc.signed%3D", "Set-Cookie": "better-auth.session_token=cookie.value; Path=/"])
        XCTAssertEqual(IshBotsAccount.sessionToken(from: answer, body: body), "abc.signed=")
    }

    func testTheSessionComesFromTheCookieWithoutTheHeader() throws {
        let answer = try response(["Set-Cookie": "other=1; Path=/, __Secure-better-auth.session_token=tok.sig%2B; Path=/; HttpOnly; Secure"])
        XCTAssertEqual(IshBotsAccount.sessionToken(from: answer, body: Data()), "tok.sig+")
    }

    func testTheSessionComesFromTheBodyLast() throws {
        XCTAssertEqual(IshBotsAccount.sessionToken(from: try response([:]), body: Data(#"{"token":"body.sig"}"#.utf8)), "body.sig")
        XCTAssertEqual(IshBotsAccount.sessionToken(from: try response([:]), body: Data(#"{"session":{"token":"nested.sig"}}"#.utf8)), "nested.sig")
        XCTAssertNil(IshBotsAccount.sessionToken(from: try response([:]), body: Data(#"{"user":{"id":"u"}}"#.utf8)))
        XCTAssertNil(IshBotsAccount.sessionToken(from: try response([:]), body: Data("not json".utf8)))
    }

    func testModelIDsAreReadFromTheList() {
        let body = Data(#"{"object":"list","data":[{"id":"anthropic/claude-sonnet-5-5"},{"id":""},{"name":"x"},{"id":"opencode-go/kimi-k3"}]}"#.utf8)
        XCTAssertEqual(IshBotsAccount.modelIDs(body), ["anthropic/claude-sonnet-5-5", "opencode-go/kimi-k3"])
        XCTAssertEqual(IshBotsAccount.preferredModels.first, "ish-auto/auto")
        XCTAssertEqual(IshBotsAccount.modelIDs(Data("<html>".utf8)), [])
    }

    func testOtherAddressesNeverGetTheDeviceKey() throws {
        // Whatever is saved on this simulator, an address that is not an Ish Bots server gets nothing.
        let url = try XCTUnwrap(URL(string: "https://api.openai.com/v1/chat/completions"))
        XCTAssertEqual(IshBotsAccount.headers(for: url), [:])
        var request = URLRequest(url: url)
        request.setValue("Bearer k", forHTTPHeaderField: "Authorization")
        let sent = CustomEndpointClient.scopedForDestination(request)
        XCTAssertNil(sent.value(forHTTPHeaderField: IshBotsAccount.headerName))
        XCTAssertEqual(sent.value(forHTTPHeaderField: "Authorization"), "Bearer k")
        XCTAssertEqual(IshBotsAccount.headers(for: nil), [:])
    }

    func testProblemsSayWhatToDo() {
        XCTAssertFalse(IshBotsAccount.Problem.deviceKey.message.isEmpty)
        XCTAssertTrue(IshBotsAccount.Problem.server(500, "boom").message.hasSuffix("boom"))
        XCTAssertEqual(IshBotsAccount.Problem.models("none").errorDescription, "none")
    }
}
