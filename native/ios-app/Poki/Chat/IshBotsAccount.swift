import Foundation

/// Ish Bots, the owner's own bots server, as a model provider. Ishoki signs in to it the way the Ish
/// Bots app does: the server's address, its device key header (`X-Device-Access-Key`), and the
/// owner's Ish Bots email and password. Only the session that comes back is kept, never the password.
/// Every model Ish Bots can run for the owner then comes through that same server (`/ishoki/v1`, the
/// OpenAI chat completions API), on Ish Bots' own connected accounts, so no model key comes to this
/// iPhone. Underneath, it is a custom provider named Ish Bots: its models are ticked, picked and used
/// like any other provider's, with the session as its key and the device key added to every request
/// for that server (and only that server).
enum IshBotsAccount {
    struct Saved: Codable, Equatable, Sendable {
        /// The server's origin, `https://host:port`.
        var server: String
        var email: String
        /// The custom provider that carries its models.
        var provider: UUID
    }

    static let headerName = "X-Device-Access-Key"
    static let modelsPath = "/ishoki/v1"
    static let providerName = "Ish Bots"
    /// The chat's model after signing in, the first one Ish Bots offers. "ish-auto/auto" is Ish Bots'
    /// Auto: the server picks the model for each request (cost, speed and quality), as for the bots.
    static let preferredModels = ["ish-auto/auto", "anthropic/claude-sonnet-5-5", "anthropic/claude-opus-5-5", "anthropic/claude-haiku-5-5"]
    private static let storeKey = "ishbots.account"
    private static let deviceKeyAccount = "ishbots.device-key"

    // MARK: The saved account

    /// The account, while its provider is still there.
    static func saved(storage: PokiStorage = .live) -> Saved? {
        guard let found = record(storage: storage), CustomProviders.provider(found.provider, storage: storage) != nil else { return nil }
        return found
    }

    static var signedIn: Bool { saved() != nil }

    static func isIshBots(_ provider: UUID, storage: PokiStorage = .live) -> Bool { saved(storage: storage)?.provider == provider }

    static func hasDeviceKey(for server: String, storage: PokiStorage = .live) -> Bool {
        guard let wanted = Self.server(from: server), record(storage: storage)?.server == wanted else { return false }
        return deviceKey(storage: storage) != nil
    }

    private static func record(storage: PokiStorage) -> Saved? {
        guard let data = storage.defaults.data(forKey: storeKey) else { return nil }
        return try? JSONDecoder().decode(Saved.self, from: data)
    }

    private static func deviceKey(storage: PokiStorage) -> String? {
        guard let data = try? Keychain.read(deviceKeyAccount, storage: storage),
              let key = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else { return nil }
        return key
    }

    // MARK: The device key on requests

    private struct Header {
        let origin: String
        let key: String
    }

    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cached: Header?
    nonisolated(unsafe) private static var cacheFilled = false

    /// The headers a request to `url` carries: the device key, only to the Ish Bots server it was
    /// saved for.
    static func headers(for url: URL?) -> [String: String] {
        guard let url, let target = Self.origin(of: url) else { return [:] }
        let header: Header? = cacheLock.withLock {
            if !cacheFilled {
                cacheFilled = true
                if let found = record(storage: .live), let key = deviceKey(storage: .live) {
                    cached = Header(origin: found.server, key: key)
                } else {
                    cached = nil
                }
            }
            return cached
        }
        guard let header, header.origin == target else { return [:] }
        return [headerName: header.key]
    }

    /// The request with the Ish Bots server's device key when it goes to that server.
    static func signed(_ request: URLRequest) -> URLRequest {
        let extra = headers(for: request.url)
        guard !extra.isEmpty else { return request }
        var signed = request
        for (name, value) in extra { signed.setValue(value, forHTTPHeaderField: name) }
        return signed
    }

    private static func forgetCache() {
        cacheLock.withLock {
            cacheFilled = false
            cached = nil
        }
    }

    // MARK: Addresses

    /// `https://host:port` for an http(s) URL, with the default port written out.
    static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        return "\(scheme)://\(host):\(port)"
    }

    /// The server's origin from what the owner typed or pasted: `https://` is assumed, and a path,
    /// query or trailing slash is dropped.
    static func server(from text: String) -> String? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.contains("://") { trimmed = "https://" + trimmed }
        guard let parts = URLComponents(string: trimmed), parts.user == nil, parts.password == nil,
              let url = parts.url else { return nil }
        return Self.origin(of: url)
    }

    // MARK: Sign-in

    enum Problem: LocalizedError, Equatable {
        case address, deviceKey, credentials, notVerified, noSession, keychain
        case server(Int, String)
        case models(String)
        case unreachable(String)

        var message: String {
            switch self {
            case .address:
                return AppLocalization.text(LocalizedStringResource("Enter the Ish Bots server’s address, the same one the Ish Bots app uses, such as https://…ts.net:10000."))
            case .deviceKey:
                return AppLocalization.text(LocalizedStringResource("The Ish Bots server turned Ishoki away. Check the device key: it is the X-Device-Access-Key value in the Ish Bots app’s server settings."))
            case .credentials:
                return AppLocalization.text(LocalizedStringResource("Ish Bots did not accept that email and password."))
            case .notVerified:
                return AppLocalization.text(LocalizedStringResource("Ish Bots wants this account’s email confirmed first. Sign in once in the Ish Bots app, then try again."))
            case .noSession:
                return AppLocalization.text(LocalizedStringResource("Ish Bots signed in but sent no session back. Try again."))
            case .keychain:
                return AppLocalization.text(LocalizedStringResource("The Keychain did not take the sign-in. Try again."))
            case .server(let status, let words):
                let start = AppLocalization.text(LocalizedStringResource("Ish Bots answered \(status)."))
                return words.isEmpty ? start : start + " " + words
            case .models(let words), .unreachable(let words):
                return words
            }
        }

        var errorDescription: String? { message }
    }

    /// Signs in, reads the models through the server, and keeps the account: the session as the Ish
    /// Bots provider's key, the device key beside it, every model ticked and the chat on the first of
    /// `preferredModels` Ish Bots offers. Returns how many models it offers. A device key left empty
    /// keeps the saved one, for the same server only.
    @MainActor
    @discardableResult
    static func signIn(server text: String, deviceKey typedKey: String, email typedEmail: String, password: String,
                       storage: PokiStorage = .live, session: URLSession = .shared) async throws -> Int {
        guard let server = Self.server(from: text), let base = URL(string: server) else { throw Problem.address }
        let previous = record(storage: storage)
        let typed = typedKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let key: String? = !typed.isEmpty ? typed : (previous?.server == server ? deviceKey(storage: storage) : nil)
        let email = typedEmail.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Sign in, as the Ish Bots app does.
        var request = URLRequest(url: base.appending(path: "api/auth/sign-in/email"))
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("rakazo://", forHTTPHeaderField: "Origin")
        if let key { request.setValue(key, forHTTPHeaderField: headerName) }
        let fields: [String: Any] = ["email": email, "password": password, "rememberMe": true]
        request.httpBody = try JSONSerialization.data(withJSONObject: fields)
        let (body, response) = try await load(request, session: session)
        switch response.statusCode {
        case 200..<300:
            break
        case 401:
            throw Problem.credentials
        case 403 where words(body).lowercased().contains("verif"):
            throw Problem.notVerified
        case 403 where !isJSON(response), 404 where !isJSON(response):
            // The server's front door, not Ish Bots: no device key, or the wrong one.
            throw Problem.deviceKey
        default:
            throw Problem.server(response.statusCode, words(body))
        }
        guard let token = sessionToken(from: response, body: body) else { throw Problem.noSession }

        // 2. The models, through the same server.
        var listing = URLRequest(url: base.appending(path: "ishoki/v1/models"))
        listing.timeoutInterval = 30
        listing.httpShouldHandleCookies = false
        listing.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let key { listing.setValue(key, forHTTPHeaderField: headerName) }
        let (listed, answer) = try await load(listing, session: session)
        let noModels = AppLocalization.text(LocalizedStringResource("This Ish Bots server has no models for Ishoki yet."))
        guard (200..<300).contains(answer.statusCode) else {
            let said = words(listed)
            throw Problem.models(isJSON(answer) && !said.isEmpty ? said : noModels + " (HTTP \(answer.statusCode))")
        }
        guard isJSON(answer) else { throw Problem.models(noModels) }
        let ids = modelIDs(listed)
        guard !ids.isEmpty else {
            throw Problem.models(AppLocalization.text(LocalizedStringResource("Ish Bots offers no models yet. Connect a model account in Ish Bots first.")))
        }

        // 3. Keep it: the session as the provider's key, the device key beside it.
        do {
            if let key {
                try Keychain.write(Data(key.utf8), account: deviceKeyAccount, storage: storage)
            } else {
                Keychain.delete(deviceKeyAccount, storage: storage)
            }
        } catch {
            throw Problem.keychain
        }
        let address = server + modelsPath
        var provider = previous.flatMap { CustomProviders.provider($0.provider, storage: storage) } ?? CustomProvider()
        provider.name = providerName
        if provider.endpoints.count != 1 || provider.endpoints[0].normalized != ModelCatalog.normalizedAddress(address) {
            provider.endpoints = [CustomEndpoint(url: address, api: .chatCompletions)]
        }
        provider.endpoints[0].api = .chatCompletions
        if provider.model.isEmpty || !ids.contains(provider.model) {
            provider.model = preferredModels.first { ids.contains($0) } ?? ids[0]
        }
        do {
            try CustomProviders.saveKey(token, for: provider.id, storage: storage)
        } catch {
            throw Problem.keychain
        }
        let stored = CustomProviders.upsert(provider, storage: storage)
        let account = Saved(server: server, email: email, provider: stored.id)
        let encoded = try JSONEncoder().encode(account)
        storage.defaults.set(encoded, forKey: storeKey)
        forgetCache()

        // 4. Its model list, every model ticked, and the chat on the preferred one.
        _ = try? await ModelCatalog.refresh(custom: stored.id, storage: storage)
        for id in ModelCatalog.listedCustom(stored.id, storage: storage) {
            ModelCatalog.set(CustomProviders.choiceID(stored.id, id), on: true, for: .custom, notify: false, storage: storage)
        }
        storage.defaults.set(stored.id.uuidString, forKey: CustomProviders.selectedKey)
        ModelKeys.setSelectedProvider(.custom, in: storage)
        ModelKeys.setSelectedModel(CustomProviders.choiceID(stored.id, stored.model), in: storage)
        ModelKeys.saved += 1

        // 5. The Ish Bots connector, on the same server, session and device key.
        if storage.defaults === UserDefaults.standard { setUpConnector(server: server, token: token, deviceKey: key) }
        return ids.count
    }

    // MARK: The Ish Bots connector

    /// The connector the chat hands tasks to the owner's bots with (the owner, Dec 24 2026: "turn the
    /// screen control off but it still goes and get things done"): `<server>/ishoki/v1/mcp` on the same
    /// server, with the same session and device key. Its tools are list_bots, ask_bot and check_bot; a
    /// bot does the task on its own computer and accounts, not on this iPhone's screen. Offered in every
    /// chat, and asks nothing first: the bots keep their own approvals (payments, messages) in Ish Bots.
    static let connectorID = "custom-ishbots"

    @MainActor
    static func setUpConnector(server: String, token: String, deviceKey: String?) {
        let store = MCPConnectors.shared
        let existing = store.connector(connectorID)
        var connector = existing ?? MCPConnector(id: connectorID, name: providerName, url: "", sign: .token,
                                                 symbol: "person.2.fill", custom: true)
        connector.name = providerName
        connector.url = server + modelsPath + "/mcp"
        connector.sign = .token
        connector.headerNames = deviceKey == nil ? nil : [headerName]
        connector.about = AppLocalization.text("Hand tasks to your Ish Bots bots. They work on their own computers and accounts, not on this iPhone's screen.")
        if let deviceKey { MCPCredentials.save(header: deviceKey, named: headerName, for: connectorID) }
        if existing == nil { store.addCustom(connector) } else { store.update(connector) }
        let account: MCPConnectorAccount
        if let first = store.accounts(of: connector).first {
            account = first
        } else {
            account = MCPConnectorAccount(id: UUID(), connector: connectorID, label: "", asks: .never)
            store.add(account)
        }
        MCPCredentials.save(token: token, for: account.id)
        Task {
            await MCPSessions.shared.close(account.id)
            await MCPSessions.shared.refresh(account, connector: connector)
        }
    }

    /// A sign-in made before the connector came (build 3104) gets it once, at launch.
    @MainActor
    static func ensureConnector() {
        guard let account = saved(), MCPConnectors.shared.connector(connectorID) == nil,
              let token = CustomProviders.key(account.provider, storage: .live) else { return }
        setUpConnector(server: account.server, token: token, deviceKey: deviceKey(storage: .live))
    }

    /// Forgets the account and its models on this iPhone, and ends the session on the server too
    /// (best effort), as the Ish Bots app's sign-out does.
    @MainActor
    static func signOut(storage: PokiStorage = .live, session: URLSession = .shared) {
        guard let account = record(storage: storage) else { return }
        let token = CustomProviders.key(account.provider, storage: storage)
        let key = deviceKey(storage: storage)
        if let token, let base = URL(string: account.server) {
            var request = URLRequest(url: base.appending(path: "api/auth/sign-out"))
            request.httpMethod = "POST"
            request.timeoutInterval = 15
            request.httpShouldHandleCookies = false
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("rakazo://", forHTTPHeaderField: "Origin")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data("{}".utf8)
            if let key { request.setValue(key, forHTTPHeaderField: headerName) }
            let ending = request
            Task { _ = try? await session.data(for: ending) }
        }
        if CustomProviders.provider(account.provider, storage: storage) != nil {
            CustomProviders.remove(account.provider, storage: storage)
        }
        if ModelKeys.selectedProvider(in: storage) == .custom, !ModelKeys.hasUsableKey(in: storage),
           let other = ModelProvider.allCases.first(where: { $0 != .custom && ModelAccounts.isSetUp($0, storage: storage) && ModelAccounts.canChat($0) }) {
            ModelKeys.setSelectedProvider(other, in: storage)
        }
        Keychain.delete(deviceKeyAccount, storage: storage)
        storage.defaults.removeObject(forKey: storeKey)
        forgetCache()
        if storage.defaults === UserDefaults.standard, let connector = MCPConnectors.shared.connector(connectorID) {
            MCPConnectors.shared.remove(connector)
        }
        ModelKeys.saved += 1
    }

    // MARK: Reading the answers

    /// The session Ish Bots sent back: the `set-auth-token` header (what its bearer sign-in uses), else
    /// the session cookie, else the token in the body, the same order the Ish Bots app reads them in.
    static func sessionToken(from response: HTTPURLResponse, body: Data) -> String? {
        if let header = response.value(forHTTPHeaderField: "set-auth-token"), let token = decoded(header) { return token }
        if let cookies = response.value(forHTTPHeaderField: "Set-Cookie"),
           let expression = try? NSRegularExpression(pattern: #"(?:^|[,;]\s*)(?:__Secure-)?better-auth\.session_token=([^;,\s]+)"#),
           let match = expression.firstMatch(in: cookies, range: NSRange(cookies.startIndex..., in: cookies)),
           let range = Range(match.range(at: 1), in: cookies),
           let token = decoded(String(cookies[range])) {
            return token
        }
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return nil }
        if let token = json["token"] as? String, let value = decoded(token) { return value }
        if let session = json["session"] as? [String: Any], let token = session["token"] as? String, let value = decoded(token) { return value }
        return nil
    }

    /// The model ids of an OpenAI-style model list.
    static func modelIDs(_ body: Data) -> [String] {
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let items = json["data"] as? [[String: Any]] else { return [] }
        return items.compactMap { $0["id"] as? String }.filter { !$0.isEmpty }
    }

    private static func decoded(_ text: String) -> String? {
        let value = (text.removingPercentEncoding ?? text).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private static func words(_ body: Data) -> String {
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return "" }
        if let text = json["message"] as? String { return text }
        if let error = json["error"] as? [String: Any], let text = error["message"] as? String { return text }
        return ""
    }

    private static func isJSON(_ response: HTTPURLResponse) -> Bool {
        (response.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased().contains("json")
    }

    private static func load(_ request: URLRequest, session: URLSession) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw Problem.unreachable(CustomEndpointClient.TransportIssue(error.code)?.words ?? error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw Problem.unreachable(AppLocalization.text(LocalizedStringResource("The Ish Bots server gave no answer.")))
        }
        return (data, http)
    }
}
