import PiSwiftMCP
import XCTest
@testable import Poki

final class ConnectorTests: XCTestCase {
    // MARK: Retrying a tool call

    /// A tool call is sent again only when the server ended the session (it never ran). A timeout, a
    /// server error or a cancel may come after the tool ran, so those are not sent twice.
    func testOnlyAnEndedSessionSendsAToolCallAgain() {
        XCTAssertTrue(MCPSessions.retriesOnFreshSession(McpSessionExpiredError(body: "")))
        XCTAssertFalse(MCPSessions.retriesOnFreshSession(CancellationError()))
        XCTAssertFalse(MCPSessions.retriesOnFreshSession(URLError(.timedOut)))
        XCTAssertFalse(MCPSessions.retriesOnFreshSession(McpHTTPError(status: 500, body: "", message: "boom")))
        XCTAssertFalse(MCPSessions.retriesOnFreshSession(McpTransportError.responseStreamFailed("cut")))
    }

    // MARK: The live check's parsing

    func testResourceMetadataComesFromA401() {
        let header = #"Bearer error="invalid_token", resource_metadata="https://pokimcp.zheha.nz/.well-known/oauth-protected-resource/mcp", scope="read""#
        XCTAssertEqual(ConnectorProbe.resourceMetadata(fromWWWAuthenticate: header)?.absoluteString,
                       "https://pokimcp.zheha.nz/.well-known/oauth-protected-resource/mcp")
        XCTAssertNil(ConnectorProbe.resourceMetadata(fromWWWAuthenticate: #"Bearer realm="x""#))
    }

    func testWellKnownAddresses() {
        let server = URL(string: "https://example.com/v1/mcp?x=1")!
        XCTAssertEqual(ConnectorProbe.protectedResourceURLs(for: server).map(\.absoluteString), [
            "https://example.com/.well-known/oauth-protected-resource/v1/mcp",
            "https://example.com/.well-known/oauth-protected-resource",
        ])
        XCTAssertEqual(ConnectorProbe.authorizationServerMetadataURLs(for: URL(string: "https://auth.example.com")!).map(\.absoluteString), [
            "https://auth.example.com/.well-known/oauth-authorization-server",
            "https://auth.example.com/.well-known/openid-configuration",
        ])
        XCTAssertEqual(ConnectorProbe.authorizationServerMetadataURLs(for: URL(string: "https://auth.example.com/tenant")!).first?.absoluteString,
                       "https://auth.example.com/.well-known/oauth-authorization-server/tenant")
    }

    func testAuthorizationServerAndRegistration() {
        let resource = Data(#"{"resource":"https://example.com/mcp","authorization_servers":["https://auth.example.com"]}"#.utf8)
        XCTAssertEqual(ConnectorProbe.authorizationServer(fromResourceMetadata: resource)?.absoluteString, "https://auth.example.com")
        XCTAssertEqual(ConnectorProbe.registration(fromAuthorizationServerMetadata: Data(#"{"registration_endpoint":"https://auth.example.com/register"}"#.utf8)), .dynamic)
        XCTAssertEqual(ConnectorProbe.registration(fromAuthorizationServerMetadata: Data(#"{"client_id_metadata_document_supported":true,"registration_endpoint":"https://a/r"}"#.utf8)), .dynamic, "what Ishoki speaks comes first")
        XCTAssertEqual(ConnectorProbe.registration(fromAuthorizationServerMetadata: Data(#"{"client_id_metadata_document_supported":true}"#.utf8)), .metadataDocument)
        XCTAssertEqual(ConnectorProbe.registration(fromAuthorizationServerMetadata: Data(#"{"issuer":"https://a"}"#.utf8)), .none)
    }

    func testTransportAndServerName() {
        XCTAssertEqual(ConnectorProbe.transport(for: URL(string: "https://a.com/sse")!), .sseLegacy)
        XCTAssertEqual(ConnectorProbe.transport(for: URL(string: "https://a.com/mcp")!), .streamableHTTP)
        let json = Data(#"{"jsonrpc":"2.0","id":1,"result":{"serverInfo":{"name":"poki-mcp","title":"Poki MCP"}}}"#.utf8)
        XCTAssertEqual(ConnectorProbe.serverName(fromInitialize: json), "Poki MCP")
        let sse = Data("event: message\ndata: {\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"serverInfo\":{\"name\":\"Linear\"}}}\n\n".utf8)
        XCTAssertEqual(ConnectorProbe.serverName(fromInitialize: sse), "Linear")
    }

    // MARK: The registry and account names

    func testEveryPresetHasAnIconANameAndAnAddress() {
        let ids = Set(MCPConnector.presets.map(\.id))
        XCTAssertEqual(ids.count, MCPConnector.presets.count, "unique ids")
        for connector in MCPConnector.presets {
            XCTAssertNotNil(URL(string: connector.url)?.host, connector.id)
            XCTAssertFalse(connector.symbol.isEmpty, connector.id)
            XCTAssertNotNil(connector.about, connector.id)
            XCTAssertFalse(connector.custom, connector.id)
        }
    }

    func testAccountsAreNamedFromTheSignIn() {
        func jwt(_ claims: String) -> String {
            let body = Data(claims.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            return "eyJhbGciOiJub25lIn0.\(body).c2ln"
        }
        XCTAssertEqual(MCPConnectors.identity(idToken: jwt(#"{"email":"sam@example.com","name":"Sam"}"#), accessToken: nil), "sam@example.com")
        XCTAssertEqual(MCPConnectors.identity(idToken: nil, accessToken: jwt(#"{"preferred_username":"sam"}"#)), "sam")
        XCTAssertNil(MCPConnectors.identity(idToken: nil, accessToken: "opaque-token"))

        let notion = MCPConnector.presets[0]
        var account = MCPConnectorAccount(id: UUID(), connector: notion.id, label: "")
        XCTAssertEqual(MCPConnectors.title(account, connector: notion, index: 1), "Notion")
        XCTAssertEqual(MCPConnectors.title(account, connector: notion, index: 2), "Notion Account 2")
        account.identity = "sam@example.com"
        XCTAssertEqual(MCPConnectors.title(account, connector: notion, index: 2), "sam@example.com")
        account.label = "Work"
        XCTAssertEqual(MCPConnectors.title(account, connector: notion, index: 2), "Notion Work", "a rename wins")
    }

    func testOldSavedConnectorsAndAccountsStillLoad() throws {
        let id = UUID()
        let oldAccounts = Data(#"[{"id":"\#(id.uuidString)","connector":"notion","label":"Personal","automatic":true,"asks":"changes","disabledTools":[],"added":700000000}]"#.utf8)
        let accounts = try JSONDecoder().decode([MCPConnectorAccount].self, from: oldAccounts)
        XCTAssertEqual(accounts.first?.label, "Personal")
        XCTAssertNil(accounts.first?.identity)
        XCTAssertEqual(MCPConnectors.title(accounts[0], connector: MCPConnector.presets[0], index: 1), "Notion Personal")

        let oldCustom = Data(#"[{"id":"custom-ab12","name":"Mine","url":"https://a.com/mcp","sign":"oauth","symbol":"puzzlepiece.extension","custom":true}]"#.utf8)
        let custom = try JSONDecoder().decode([MCPConnector].self, from: oldCustom)
        XCTAssertEqual(custom.first?.name, "Mine")
        XCTAssertNil(custom.first?.clientID)
        XCTAssertNil(custom.first?.headerNames)
    }

    // MARK: Deferred sign-in for custom connectors

    @MainActor
    private func makeIsolatedStore() -> (store: MCPConnectors, suiteName: String) {
        let suiteName = "poki.tests.connectors.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (MCPConnectors(defaults: defaults, publishCapsules: false), suiteName)
    }

    @MainActor
    private func makeDeferredConnector(id: String = "custom-acme", name: String = "Acme Server", signInWhenNeeded: Bool? = true) -> MCPConnector {
        var connector = MCPConnector(id: id, name: name, url: "https://acme.example.com/mcp", sign: .oauth,
                                     symbol: "puzzlepiece.extension", custom: true)
        connector.signInWhenNeeded = signInWhenNeeded
        return connector
    }

    @MainActor
    func testDeferredSignInConnectorIsRecognizedOnlyOnWholeOwnerMentions() {
        let (store, suiteName) = makeIsolatedStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        let acme = makeDeferredConnector(id: "custom-acme", name: "Acme", signInWhenNeeded: true)
        let acmeCloud = makeDeferredConnector(id: "custom-acme-cloud", name: "AcmeCloud", signInWhenNeeded: true)
        let eager = makeDeferredConnector(id: "custom-eager", name: "Eager", signInWhenNeeded: false)
        store.addCustom(acme)
        store.addCustom(acmeCloud)
        store.addCustom(eager)

        XCTAssertEqual(store.deferredSignIn.map(\.id), [acme.id, acmeCloud.id])
        XCTAssertEqual(store.mentionable.map(\.id), [acme.id, acmeCloud.id])
        XCTAssertTrue(store.connected.isEmpty)

        // Case-insensitive whole mentions and trailing punctuation match cleanly.
        for text in ["please ask @acme about today's tasks", "Ask @Acme.", "(@Acme), help!", "Ask @Acme?"] {
            let hit = ConnectorTools.mentioned(in: text, store: store)
            XCTAssertEqual(hit.deferredConnectors, [acme.id], text)
            XCTAssertTrue(hit.accounts.isEmpty, text)
        }

        // Emails, URLs, dotted domains, longer name prefixes, and non-deferred connectors must not match.
        XCTAssertTrue(ConnectorTools.mentioned(in: "Reply to user@acme.example for details", store: store).deferredConnectors.isEmpty)
        XCTAssertTrue(ConnectorTools.mentioned(in: "Check @acme.example status", store: store).deferredConnectors.isEmpty)
        XCTAssertTrue(ConnectorTools.mentioned(in: "Visit https://example.com/@acme/post", store: store).deferredConnectors.isEmpty)
        XCTAssertTrue(ConnectorTools.mentioned(in: "Visit https://[2001:db8::1]/(@Acme)", store: store).deferredConnectors.isEmpty)
        XCTAssertTrue(ConnectorTools.mentioned(in: "Visit https://user@[2001:db8::1]/(@Acme)", store: store).deferredConnectors.isEmpty)
        XCTAssertTrue(ConnectorTools.mentioned(in: "Visit https://user;tag@localhost/(@Acme)", store: store).deferredConnectors.isEmpty)
        XCTAssertTrue(ConnectorTools.mentioned(in: "Visit https://user;tag@[2001:db8::1]/(@Acme)", store: store).deferredConnectors.isEmpty)
        XCTAssertTrue(ConnectorTools.mentioned(in: "Visit https://user(foo)@localhost/(@Acme)", store: store).deferredConnectors.isEmpty)
        XCTAssertTrue(ConnectorTools.mentioned(in: "Visit https://user(foo)@[2001:db8::1]/(@Acme)", store: store).deferredConnectors.isEmpty)
        XCTAssertTrue(ConnectorTools.mentioned(in: "Visit https://例子.中国/(@Acme)", store: store).deferredConnectors.isEmpty)
        XCTAssertTrue(ConnectorTools.mentioned(in: "Visit https://abc例子.cn/(@Acme)", store: store).deferredConnectors.isEmpty)
        XCTAssertTrue(ConnectorTools.mentioned(in: "url=https://example.com/(@Acme)", store: store).deferredConnectors.isEmpty)
        XCTAssertTrue(ConnectorTools.mentioned(in: "URL:https://example.com/(@Acme)", store: store).deferredConnectors.isEmpty)
        XCTAssertTrue(ConnectorTools.mentioned(in: "link=https://例子.中国/(@Acme)", store: store).deferredConnectors.isEmpty)
        XCTAssertTrue(ConnectorTools.mentioned(in: "Check 例子.中国/(@Acme)", store: store).deferredConnectors.isEmpty)
        XCTAssertTrue(ConnectorTools.mentioned(in: "Check 目录/(@Acme)", store: store).deferredConnectors.isEmpty)
        XCTAssertTrue(ConnectorTools.mentioned(in: "Check folder/(@Acme)", store: store).deferredConnectors.isEmpty)
        XCTAssertTrue(ConnectorTools.mentioned(in: "Check @Acme/file", store: store).deferredConnectors.isEmpty)
        XCTAssertTrue(ConnectorTools.mentioned(in: "Check @Acme/目录", store: store).deferredConnectors.isEmpty)
        XCTAssertTrue(ConnectorTools.mentioned(in: "Check @Acme/目录/携程", store: store).deferredConnectors.isEmpty)
        XCTAssertTrue(ConnectorTools.mentioned(in: "Check www.trip.com/@acme/hotels", store: store).deferredConnectors.isEmpty)
        XCTAssertTrue(ConnectorTools.mentioned(in: "Send to foo.bar@acme.com", store: store).deferredConnectors.isEmpty)
        XCTAssertTrue(ConnectorTools.mentioned(in: "Send to \"hello\"@Acme", store: store).deferredConnectors.isEmpty)
        XCTAssertTrue(ConnectorTools.mentioned(in: "Send to \"@Acme\"@example.com", store: store).deferredConnectors.isEmpty)
        XCTAssertTrue(ConnectorTools.mentioned(in: "Send to \"hello @Acme\"@example.com", store: store).deferredConnectors.isEmpty)
        XCTAssertTrue(ConnectorTools.mentioned(in: "Check @Acme.中国 status", store: store).deferredConnectors.isEmpty)
        XCTAssertTrue(ConnectorTools.mentioned(in: "Send to user!@acme", store: store).deferredConnectors.isEmpty)
        XCTAssertTrue(ConnectorTools.mentioned(in: "Send to user's@acme", store: store).deferredConnectors.isEmpty)
        XCTAssertEqual(
            ConnectorTools.mentioned(in: "Type \"@Acme\" to connect", store: store).deferredConnectors,
            [acme.id]
        )
        XCTAssertEqual(
            ConnectorTools.mentioned(in: "Compare \"a\" @Acme \"b\"@example.com", store: store).deferredConnectors,
            [acme.id]
        )
        XCTAssertEqual(
            ConnectorTools.mentioned(in: "Ask @Acme/@AcmeCloud", store: store).deferredConnectors,
            [acme.id, acmeCloud.id]
        )
        XCTAssertTrue(ConnectorTools.mentioned(in: "please ask @Eager about tasks", store: store).deferredConnectors.isEmpty)
        XCTAssertTrue(ConnectorTools.mentioned(in: "summarize my inbox", store: store).deferredConnectors.isEmpty)
        XCTAssertEqual(
            ConnectorTools.mentioned(in: "Send to user@example.com via @Acme", store: store).deferredConnectors,
            [acme.id]
        )

        // Mentioning @AcmeCloud must trigger only AcmeCloud, never the shorter prefix Acme.
        let cloudOnly = ConnectorTools.mentioned(in: "Check @AcmeCloud status", store: store)
        XCTAssertEqual(cloudOnly.deferredConnectors, [acmeCloud.id])

        // Attached file contents containing emails or @mentions must not trigger sign-in.
        let doc = ChatTextDocument(name: "notes.txt", content: "Contact user@acme.example or ping @Acme and @AcmeCloud.")
        let fencedDoc = ChatTextDocument(name: "nested.md", content: "~~~\n@Acme inside fenced file\n~~~")
        let withAttachments = ["Summarize these files", doc.modelText, fencedDoc.modelText].joined(separator: "\n\n")
        XCTAssertTrue(ConnectorTools.mentioned(in: withAttachments, store: store).deferredConnectors.isEmpty)
        XCTAssertTrue(ConnectorTools.mentioned(in: doc.modelText, store: store).deferredConnectors.isEmpty)

        // Owner mention combined with an attachment still recognizes the owner's own mention only.
        let ownerMentionWithAttachment = ["Ask @Acme to summarize", doc.modelText].joined(separator: "\n\n")
        XCTAssertEqual(ConnectorTools.mentioned(in: ownerMentionWithAttachment, store: store).deferredConnectors, [acme.id])

        // Multi-account connected service still matches all its accounts via @Connector.
        let work = MCPConnectorAccount(id: UUID(), connector: "notion", label: "Work")
        let personal = MCPConnectorAccount(id: UUID(), connector: "notion", label: "Personal")
        store.add(work)
        store.add(personal)
        XCTAssertEqual(ConnectorTools.mentioned(in: "Search @Notion please", store: store).accounts, [work.id, personal.id])
        XCTAssertEqual(ConnectorTools.mentioned(in: "Search @NotionWork please", store: store).accounts, [work.id])
    }

    @MainActor
    func testDeferredSignInTriggersOnFirstUseAndRefreshesTools() async throws {
        let (store, suiteName) = makeIsolatedStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        let deferred = makeDeferredConnector(id: "custom-acme", name: "Acme", signInWhenNeeded: true)
        store.addCustom(deferred)

        let tool = try JSONDecoder().decode(McpTool.self, from: Data(#"{"name":"list_issues","description":"List open issues"}"#.utf8))
        let mentioned = ConnectorTools.mentioned(in: "check @Acme open issues", store: store)
        XCTAssertEqual(mentioned.deferredConnectors, [deferred.id])

        var authorizeCalls = 0
        var refreshCalls = 0
        let outcome = await ConnectorTools.prepare(
            mentioned,
            store: store,
            authorize: { _, connector in
                authorizeCalls += 1
                XCTAssertEqual(connector.id, deferred.id)
            },
            identity: { _ in "sam@acme.example" },
            deleteCredentials: { _ in XCTFail("credentials must not be deleted on success") },
            refresh: { account, connector in
                await MainActor.run {
                    refreshCalls += 1
                    XCTAssertEqual(connector.id, deferred.id)
                    XCTAssertEqual(account.identity, "sam@acme.example")
                    store.reached(account.id, tools: [tool])
                }
            }
        )

        XCTAssertEqual(authorizeCalls, 1)
        XCTAssertEqual(refreshCalls, 1)
        XCTAssertEqual(outcome.signedInAccounts.count, 1)
        XCTAssertTrue(outcome.cancelledConnectors.isEmpty)
        XCTAssertTrue(outcome.failures.isEmpty)
        XCTAssertNil(store.signInProblems[deferred.id])
        XCTAssertEqual(store.accounts(of: deferred).count, 1)
        XCTAssertTrue(store.deferredSignIn.isEmpty)

        let agentTools = ConnectorTools.tools(mentioned: mentioned, store: store) { _, _, _ in true }
        XCTAssertEqual(agentTools.map(\.name), ["acme__list_issues"])

        // Once signed in, subsequent mentions resolve to the created account and must not trigger sign-in again.
        let secondMention = ConnectorTools.mentioned(in: "check @Acme again", store: store)
        XCTAssertEqual(secondMention.accounts, Set(outcome.signedInAccounts))
        XCTAssertTrue(secondMention.deferredConnectors.isEmpty)

        await ConnectorTools.prepare(
            secondMention,
            store: store,
            authorize: { _, _ in
                XCTFail("sign-in must not run again after an account already exists")
            },
            refresh: { _, _ in
                XCTFail("tools are already cached and must not refresh unnecessarily")
            }
        )
    }

    @MainActor
    func testDeferredSignInFailurePreservesConcurrentAccountFromSettings() async throws {
        for failure in [MCPConnectorError.cancelled as Error, URLError(.timedOut)] {
            let (store, suiteName) = makeIsolatedStore()
            defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

            let deferred = makeDeferredConnector(id: "custom-acme", name: "Acme", signInWhenNeeded: true)
            store.addCustom(deferred)
            let tool = try JSONDecoder().decode(McpTool.self, from: Data(#"{"name":"search"}"#.utf8))
            let settingsAccount = MCPConnectorAccount(id: UUID(), connector: deferred.id, label: "Settings")
            var deletedCredentialIDs: [UUID] = []
            var attemptAccountID: UUID?

            let mentioned = ConnectorTools.mentioned(in: "ask @Acme", store: store)
            let outcome = await ConnectorTools.prepare(
                mentioned,
                store: store,
                authorize: { candidate, _ in
                    attemptAccountID = candidate.id
                    // While chat sign-in is pending, the owner adds an account for the same connector in Settings.
                    store.add(settingsAccount)
                    store.reached(settingsAccount.id, tools: [tool])
                    throw failure
                },
                deleteCredentials: { deletedCredentialIDs.append($0) },
                refresh: { _, _ in
                    XCTFail("settings account already has tools and must not refresh")
                }
            )

            XCTAssertEqual(store.accounts(of: deferred).map(\.id), [settingsAccount.id])
            XCTAssertEqual(store.tools[settingsAccount.id]?.map(\.name), ["search"])
            XCTAssertNil(store.signInProblems[deferred.id])
            XCTAssertEqual(deletedCredentialIDs, [attemptAccountID].compactMap { $0 })
            XCTAssertFalse(deletedCredentialIDs.contains(settingsAccount.id))
            XCTAssertTrue(outcome.signedInAccounts.isEmpty)

            // Verify persistence also kept the concurrent Settings account intact.
            let reloaded = MCPConnectors(defaults: UserDefaults(suiteName: suiteName)!, publishCapsules: false)
            XCTAssertEqual(reloaded.accounts(of: deferred).map(\.id), [settingsAccount.id])
        }
    }

    @MainActor
    func testManuallyRemovedAccountDuringRefreshDoesNotReappear() async throws {
        let (store, suiteName) = makeIsolatedStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        let deferred = makeDeferredConnector(id: "custom-acme", name: "Acme", signInWhenNeeded: true)
        store.addCustom(deferred)
        let tool = try JSONDecoder().decode(McpTool.self, from: Data(#"{"name":"list"}"#.utf8))

        let mentioned = ConnectorTools.mentioned(in: "ask @Acme", store: store)
        var signedInID: UUID?
        let outcome = await ConnectorTools.prepare(
            mentioned,
            store: store,
            authorize: { candidate, _ in
                signedInID = candidate.id
            },
            identity: { _ in nil },
            deleteCredentials: { _ in },
            refresh: { account, _ in
                // Owner removes the account while tool refresh is still running, then refresh completes late.
                await MainActor.run { store.remove(account) }
                await MainActor.run { store.reached(account.id, tools: [tool]) }
            }
        )

        XCTAssertNotNil(signedInID)
        XCTAssertTrue(store.accounts(of: deferred).isEmpty, "removed account must not be re-added")
        if let signedInID {
            XCTAssertNil(store.tools[signedInID], "late refresh must not populate tools for a removed account")
        }
        XCTAssertTrue(outcome.signedInAccounts.isEmpty)
        XCTAssertTrue(ConnectorTools.tools(mentioned: mentioned, store: store) { _, _, _ in true }.isEmpty)

        let reloaded = MCPConnectors(defaults: UserDefaults(suiteName: suiteName)!, publishCapsules: false)
        XCTAssertTrue(reloaded.accounts(of: deferred).isEmpty)
    }

    @MainActor
    func testDeferredSignInHonorsPreparationTimeoutForSlowToolRefresh() async throws {
        let (store, suiteName) = makeIsolatedStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        let deferred = makeDeferredConnector(id: "custom-acme", name: "Acme", signInWhenNeeded: true)
        store.addCustom(deferred)
        let tool = try JSONDecoder().decode(McpTool.self, from: Data(#"{"name":"slow_tool"}"#.utf8))

        let mentioned = ConnectorTools.mentioned(in: "ask @Acme", store: store)
        var refreshFinished = false
        let clock = ContinuousClock()
        let start = clock.now

        let outcome = await ConnectorTools.prepare(
            mentioned,
            store: store,
            authorize: { _, _ in
                // User interaction time is separate from the refresh deadline.
                try? await Task.sleep(for: .milliseconds(30))
            },
            identity: { _ in nil },
            deleteCredentials: { _ in },
            refresh: { account, _ in
                try? await Task.sleep(for: .milliseconds(600))
                await MainActor.run {
                    store.reached(account.id, tools: [tool])
                    refreshFinished = true
                }
            },
            timeout: .milliseconds(80)
        )

        let elapsed = start.duration(to: clock.now)
        XCTAssertLessThan(elapsed, .milliseconds(450), "slow refresh after sign-in must respect the preparation deadline")
        XCTAssertFalse(refreshFinished, "prepare must return at the deadline before the slow refresh finishes")
        XCTAssertEqual(outcome.signedInAccounts.count, 1)
        XCTAssertEqual(store.accounts(of: deferred).count, 1)

        // Wait for the background refresh to finish so tools become available for the next message.
        try? await Task.sleep(for: .milliseconds(700))
        XCTAssertTrue(refreshFinished)
        let nextTools = ConnectorTools.tools(mentioned: mentioned, store: store) { _, _, _ in true }
        XCTAssertEqual(nextTools.map(\.name), ["acme__slow_tool"])
    }

    @MainActor
    func testDeferredSignInCancellationRollsBackAndReportsCleanError() async throws {
        let (store, suiteName) = makeIsolatedStore()
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        let deferred = makeDeferredConnector(id: "custom-acme", name: "Acme", signInWhenNeeded: true)
        store.addCustom(deferred)

        let mentioned = ConnectorTools.mentioned(in: "ask @Acme", store: store)
        var deletedCredentialIDs: [UUID] = []
        var attemptID: UUID?
        let cancelledOutcome = await ConnectorTools.prepare(
            mentioned,
            store: store,
            authorize: { candidate, _ in
                attemptID = candidate.id
                throw MCPConnectorError.cancelled
            },
            deleteCredentials: { deletedCredentialIDs.append($0) },
            refresh: { _, _ in
                XCTFail("refresh must not run after sign-in cancellation")
            }
        )

        XCTAssertTrue(cancelledOutcome.signedInAccounts.isEmpty)
        XCTAssertEqual(cancelledOutcome.cancelledConnectors, [deferred.id])
        XCTAssertEqual(cancelledOutcome.failures[deferred.id], MCPConnectorError.cancelled.errorDescription)
        XCTAssertEqual(store.signInProblems[deferred.id], MCPConnectorError.cancelled.errorDescription)
        XCTAssertEqual(deletedCredentialIDs, [attemptID].compactMap { $0 })
        XCTAssertTrue(store.accounts(of: deferred).isEmpty, "cancelled sign-in must leave no account behind")
        XCTAssertTrue(store.connected.isEmpty)
        XCTAssertEqual(store.deferredSignIn.map(\.id), [deferred.id])
        XCTAssertTrue(ConnectorTools.tools(mentioned: mentioned, store: store) { _, _, _ in true }.isEmpty)

        // Retrying later and succeeding clears the recorded sign-in problem.
        let tool = try JSONDecoder().decode(McpTool.self, from: Data(#"{"name":"ping"}"#.utf8))
        let retryOutcome = await ConnectorTools.prepare(
            mentioned,
            store: store,
            authorize: { _, _ in },
            identity: { _ in nil },
            deleteCredentials: { _ in },
            refresh: { account, _ in
                await MainActor.run { store.reached(account.id, tools: [tool]) }
            }
        )

        XCTAssertEqual(retryOutcome.signedInAccounts.count, 1)
        XCTAssertNil(store.signInProblems[deferred.id])
        XCTAssertEqual(store.accounts(of: deferred).count, 1)
    }
}
