import Foundation
import PiSwiftAgent
import PiSwiftAI
import PiSwiftMCP

/// The connectors' tools as pi tools for the chat's loop. Each account's tools carry its own prefix
/// ("notion__search", "notion2__search" for a second account), so the model can tell accounts apart,
/// and the description says which account it is. A tool that is not marked read only goes through
/// Poki's approvals first (the account's Ask setting decides), as a step on the phone does.
@MainActor
enum ConnectorTools {
    /// Asks the owner, through Poki's approvals, whether a connector's step may run.
    typealias Clearance = @MainActor (_ connector: String, _ summary: String, _ always: Bool) async -> Bool

    /// Accounts and deferred-sign-in connectors referenced by a message.
    struct Mentioned: Equatable {
        var accounts: Set<UUID> = []
        var deferredConnectors: [String] = []
    }

    /// Outcome of preparing connectors before a message runs.
    struct PreparationOutcome: Equatable {
        var signedInAccounts: [UUID] = []
        var cancelledConnectors: [String] = []
        var failures: [String: String] = [:]
    }

    /// The tools of every account in use for a message: those used automatically, and those it
    /// mentions with @.
    static func tools(mentioned: Mentioned, store: MCPConnectors = .shared, clear: @escaping Clearance) -> [AgentTool] {
        var out: [AgentTool] = []
        var taken = Set<String>()
        let deferred = Set(mentioned.deferredConnectors)
        for connector in store.all {
            for (index, account) in store.accounts(of: connector).enumerated()
            where account.automatic || mentioned.accounts.contains(account.id) || deferred.contains(connector.id) {
                let prefix = connector.slug + (index == 0 ? "" : "\(index + 1)")
                let title = store.title(account)
                for tool in store.tools[account.id] ?? [] where !account.disabledTools.contains(tool.name) {
                    let name = uniqueName(prefix: prefix, tool: tool.name, taken: &taken)
                    out.append(agentTool(name: name, tool: tool, title: title, account: account, connector: connector, store: store, clear: clear))
                }
            }
        }
        return out
    }

    static func tools(mentioned: Set<UUID>, store: MCPConnectors = .shared, clear: @escaping Clearance) -> [AgentTool] {
        tools(mentioned: Mentioned(accounts: mentioned), store: store, clear: clear)
    }

    /// The accounts and deferred-sign-in connectors a message mentions: "@Notion" for every Notion
    /// account, "@NotionWork" for one, and "@Custom" for a sign-in-when-needed connector without an
    /// account yet. Ignores attached document blocks, email addresses, and partial name prefixes.
    static func mentioned(in text: String, store: MCPConnectors = .shared) -> Mentioned {
        let ownerText = stripAttachedFiles(from: text)
        var out = Mentioned()
        var grouped: [String: (handle: String, order: Int, targets: [MentionTarget])] = [:]
        var nextOrder = 0
        func register(_ handle: String, _ target: MentionTarget) {
            let key = handle.lowercased()
            if var existing = grouped[key] {
                existing.targets.append(target)
                grouped[key] = existing
            } else {
                grouped[key] = (handle, nextOrder, [target])
                nextOrder += 1
            }
        }

        for connector in store.connected {
            let connectorHandle = connector.handle
            for account in store.accounts(of: connector) {
                if !connectorHandle.isEmpty {
                    register("@" + connectorHandle, .account(account.id))
                }
                let accountHandle = store.title(account).replacingOccurrences(of: " ", with: "")
                if !accountHandle.isEmpty, accountHandle.caseInsensitiveCompare(connectorHandle) != .orderedSame {
                    register("@" + accountHandle, .account(account.id))
                }
            }
        }
        for connector in store.deferredSignIn {
            let handle = connector.handle
            guard !handle.isEmpty else { continue }
            register("@" + handle, .deferred(connector.id))
        }

        // Match longest handles first so a longer name such as "@AcmeCloud" claims its span and
        // never triggers a shorter prefix connector like "@Acme".
        let ordered = grouped.values.sorted { lhs, rhs in
            if lhs.handle.count != rhs.handle.count {
                return lhs.handle.count > rhs.handle.count
            }
            return lhs.order < rhs.order
        }

        struct Candidate {
            let range: Range<String.Index>
            let priority: Int
            let targets: [MentionTarget]
        }

        var candidates: [Candidate] = []
        var scanContext = MentionLexicon.ScanContext(ownerText)
        for (priority, entry) in ordered.enumerated() {
            for range in mentionRanges(of: entry.handle, in: &scanContext) {
                candidates.append(Candidate(range: range, priority: priority, targets: entry.targets))
            }
        }
        candidates.sort { lhs, rhs in
            if lhs.range.lowerBound != rhs.range.lowerBound {
                return lhs.range.lowerBound < rhs.range.lowerBound
            }
            return lhs.priority < rhs.priority
        }

        var lastClaimedUpper: String.Index?
        var expandedPriorities = Set<Int>()
        var deferredSeen = Set<String>()
        for candidate in candidates {
            if let upper = lastClaimedUpper, candidate.range.lowerBound < upper {
                continue
            }
            lastClaimedUpper = candidate.range.upperBound
            guard expandedPriorities.insert(candidate.priority).inserted else { continue }
            for target in candidate.targets {
                switch target {
                case .account(let id):
                    out.accounts.insert(id)
                case .deferred(let connectorID):
                    if deferredSeen.insert(connectorID).inserted {
                        out.deferredConnectors.append(connectorID)
                    }
                }
            }
        }
        return out
    }

    private enum MentionTarget {
        case account(UUID)
        case deferred(String)
    }

    /// Removes fenced `ChatTextDocument.modelText` blocks appended to a message so document contents
    /// never trigger connector mentions or sign-in prompts.
    static func stripAttachedFiles(from text: String) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var kept: [Substring] = []
        var i = 0
        while i < lines.count {
            let atBlockStart = i == 0 || lines[i - 1].isEmpty
            if atBlockStart,
               lines[i].hasPrefix("Attached file: "),
               i + 2 < lines.count {
                let fence = lines[i + 1]
                if fence.count >= 3, fence.allSatisfy({ $0 == "~" }),
                   let close = ((i + 2)..<lines.count).first(where: { lines[$0] == fence }),
                   close == lines.count - 1 || lines[close + 1].isEmpty {
                    i = close + 1
                    continue
                }
            }
            kept.append(lines[i])
            i += 1
        }
        return kept.joined(separator: "\n")
    }

    /// Finds whole-mention occurrences of `@Handle` in user-authored text, excluding emails,
    /// URLs, dotted domains, and partial identifier prefixes while allowing case-insensitive
    /// matches and trailing punctuation.
    private static func mentionRanges(
        of handle: String,
        in context: inout MentionLexicon.ScanContext
    ) -> [Range<String.Index>] {
        let text = context.text
        guard !handle.isEmpty, !text.isEmpty else { return [] }
        var ranges: [Range<String.Index>] = []
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let range = text.range(of: handle, options: .caseInsensitive, range: searchStart..<text.endIndex) {
            if MentionLexicon.isValidExplicitMention(range, in: &context) {
                ranges.append(range)
            }
            searchStart = range.upperBound
        }
        return ranges
    }

    /// Triggers first-use sign-in for mentioned deferred connectors, then reaches every account
    /// whose tools are not known yet before a message that may use them. User sign-in runs without
    /// the refresh deadline; tool refreshes (including for newly signed-in accounts) share the
    /// bounded wait so slow servers do not block the message.
    @discardableResult
    static func prepare(
        _ mentioned: Mentioned,
        store: MCPConnectors = .shared,
        authorize: @escaping @MainActor (MCPConnectorAccount, MCPConnector) async throws -> Void = { account, connector in
            try await MCPSignIn.signIn(account, connector: connector)
        },
        identity: @escaping @MainActor (UUID) -> String? = { accountID in
            let tokens = MCPCredentials.oauth(accountID)?.tokens
            return MCPConnectors.identity(idToken: tokens?.idToken, accessToken: tokens?.accessToken)
        },
        deleteCredentials: @escaping @MainActor (UUID) -> Void = { accountID in
            MCPCredentials.delete(accountID)
        },
        refresh: @escaping @Sendable (MCPConnectorAccount, MCPConnector) async -> Void = { account, connector in
            await MCPSessions.shared.refresh(account, connector: connector)
        },
        timeout: Duration = .seconds(6)
    ) async -> PreparationOutcome {
        var outcome = PreparationOutcome()
        var accounts = mentioned.accounts

        for connectorID in mentioned.deferredConnectors {
            guard !Task.isCancelled else { break }
            guard let connector = store.connector(connectorID),
                  connector.signInWhenNeeded == true,
                  store.accounts(of: connector).isEmpty else { continue }
            var candidate = MCPConnectorAccount(id: UUID(), connector: connector.id, label: "")
            let attemptID = candidate.id
            store.clearSignInProblem(connector.id)
            do {
                try await authorize(candidate, connector)
                guard store.connector(connector.id) != nil, !store.wasRemoved(attemptID) else {
                    deleteCredentials(attemptID)
                    continue
                }
                if let existing = store.accounts.first(where: { $0.id == attemptID }) {
                    store.clearSignInProblem(connector.id)
                    accounts.insert(existing.id)
                    outcome.signedInAccounts.append(existing.id)
                } else if !store.accounts(of: connector).isEmpty {
                    // Another flow (such as Settings) added an account while awaiting sign-in.
                    deleteCredentials(attemptID)
                    for live in store.accounts(of: connector) { accounts.insert(live.id) }
                } else {
                    candidate.identity = identity(attemptID)
                    store.add(candidate)
                    accounts.insert(candidate.id)
                    outcome.signedInAccounts.append(candidate.id)
                }
            } catch {
                // Only roll back the account owned by this sign-in attempt; keep concurrent accounts.
                if let ownAccount = store.accounts.first(where: { $0.id == attemptID }) {
                    store.remove(ownAccount)
                } else {
                    deleteCredentials(attemptID)
                }
                let words = MCPConnectorError.words(error)
                if case MCPConnectorError.cancelled = error {
                    outcome.cancelledConnectors.append(connector.id)
                }
                outcome.failures[connector.id] = words
                if store.accounts(of: connector).isEmpty {
                    store.signInFailed(connector.id, words)
                } else {
                    store.clearSignInProblem(connector.id)
                }
                AppLog.shared.add("connector", "\(connector.id) sign-in: \(words)")
            }
        }

        let pending = store.accounts.compactMap { account -> (MCPConnectorAccount, MCPConnector)? in
            guard account.automatic || accounts.contains(account.id), store.tools[account.id] == nil, store.problems[account.id] == nil,
                  let connector = store.connector(account.connector) else { return nil }
            return (account, connector)
        }
        if !pending.isEmpty {
            let work = Task {
                await withTaskGroup(of: Void.self) { group in
                    for (account, connector) in pending { group.addTask { await refresh(account, connector) } }
                }
            }
            await waitForPreparation(work, timeout: timeout)
        }
        outcome.signedInAccounts.removeAll { id in !store.accounts.contains(where: { $0.id == id }) }
        return outcome
    }

    @discardableResult
    static func prepare(_ accounts: Set<UUID>, store: MCPConnectors = .shared) async -> PreparationOutcome {
        await prepare(Mentioned(accounts: accounts), store: store)
    }

    static func waitForPreparation(_ work: Task<Void, Never>, timeout: Duration = .seconds(6)) async {
        // A task group still waits for a cancelled child awaiting work.value. Keep the refresh
        // independent so its tools can arrive later, but finish this message's wait on time or cancel.
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let completed = Task { await work.value; continuation.finish() }
        let deadline = Task {
            try? await Task.sleep(for: timeout)
            continuation.finish()
        }
        defer { completed.cancel(); deadline.cancel() }
        for await _ in stream {}
    }

    private static func agentTool(name: String, tool: McpTool, title: String, account: MCPConnectorAccount, connector: MCPConnector,
                                  store: MCPConnectors, clear: @escaping Clearance) -> AgentTool {
        let schema = (tool.inputSchema?.value as? [String: Any]) ?? ["type": "object", "properties": [String: Any]()]
        let about = tool.description ?? tool.title ?? tool.name
        let readOnly = tool.annotations?.readOnlyHint == true
        let toolName = tool.name
        let label = tool.annotations?.title ?? tool.title ?? tool.name
        return AgentTool(label: label, name: name,
                         description: "[\(title) connector] \(about)",
                         parameters: schema.mapValues { AnyCodable($0) }) { _, params, signal, _ in
            let asks: Bool = switch account.asks {
            case .never: false
            case .always: true
            case .changes: !readOnly
            }
            if asks {
                let summary = AppLocalization.text(LocalizedStringResource("Use \(label) in \(title)"))
                let allowed = await clear(title, summary, account.asks == .always)
                if !allowed {
                    return AgentToolResult(content: [.text(TextContent(text: "The owner did not approve this \(title) step. It was not run."))], isError: true)
                }
            }
            do {
                let result = try await MCPSessions.shared.call(toolName, arguments: params, account: account, connector: connector, signal: signal)
                let blocks = resolveMcpResultContent(result)
                let line = "\(connector.id) \(toolName): \(result.isError ? "error" : "ok")"
                await MainActor.run { AppLog.shared.add("connector", line) }
                return AgentToolResult(content: blocks.isEmpty ? [.text(TextContent(text: "Done."))] : blocks, isError: result.isError)
            } catch {
                let words = MCPConnectorError.words(error)
                await MainActor.run { store.failed(account.id, words) }
                return AgentToolResult(content: [.text(TextContent(text: "\(title) could not be reached: \(words)"))], isError: true)
            }
        }
    }

    /// `prefix__tool`, within the 64 characters providers allow, made of letters, digits, _ and -.
    static func uniqueName(prefix: String, tool: String, taken: inout Set<String>) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        let clean = String(String.UnicodeScalarView(tool.unicodeScalars.map { allowed.contains($0) ? $0 : "_" }))
        var name = String((prefix + "__" + clean).prefix(64))
        var n = 2
        while !taken.insert(name).inserted {
            let tail = "_\(n)"
            name = String((prefix + "__" + clean).prefix(64 - tail.count)) + tail
            n += 1
        }
        return name
    }
}
