import XCTest
@testable import Poki

/// The owner: the list that follows the caret finds the app being typed, also while a Pinyin keyboard
/// is still composing, and offers connectors after @.
@MainActor
final class MentionSearchTests: XCTestCase {
    private let taobao = "com.taobao.taobao4iphone"

    private func ids(_ query: String, pending: Bool = false, explicit: Bool = false) -> [String] {
        MentionSearch.matches(query, pending: pending, explicit: explicit).map(\.capsule.id)
    }

    func testLatinWordFindsTheAppByItsStart() {
        let found = MentionSearch.query(before: "open Taob", pendingStart: nil)
        XCTAssertEqual(found?.text, "Taob")
        XCTAssertEqual(found?.start, 5)
        XCTAssertEqual(ids("Taob").first, taobao)
    }

    func testTwoLettersAreNotAQueryWithoutAt() {
        XCTAssertNil(MentionSearch.query(before: "go", pendingStart: nil))
    }

    func testPendingPinyinFindsTheChineseName() {
        // The keyboard composes "tao'b" after 打开.
        let found = MentionSearch.query(before: "打开tao'b", pendingStart: 2)
        XCTAssertEqual(found?.text, "tao'b")
        XCTAssertEqual(found?.start, 2)
        XCTAssertTrue(ids("tao'b", pending: true).contains(taobao))
        XCTAssertTrue(ids("tb", pending: true).contains(taobao))
    }

    /// The owner, Nov 20 2026: Pinyin's pending letters spell a Chinese name. "sla" still composing
    /// is not Slack, and "tao" composing finds 淘宝 by its Pinyin, not Taobao by its Latin name.
    func testPendingPinyinLettersMatchOnlyChineseNamesByTheirPinyin() {
        XCTAssertTrue(ids("Sla").contains("com.tinyspeck.chatlyio"))
        XCTAssertFalse(ids("sla", pending: true).contains("com.tinyspeck.chatlyio"))
        XCTAssertTrue(ids("tao", pending: true).contains(taobao))
    }

    /// The Pinyin keyboard composes with a six-per-em space between syllables ("t\u{2006}b").
    func testPinyinSyllableSpacesDoNotStopTheMatch() {
        XCTAssertTrue(ids("t\u{2006}b", pending: true).contains(taobao))
        XCTAssertTrue(ids("tao\u{2006}bao", pending: true).contains(taobao))
    }

    func testCommittedChineseFindsTheNameFromTheEndOfTheRun() {
        let found = MentionSearch.query(before: "帮我打开淘", pendingStart: nil)
        XCTAssertEqual(found?.text, "淘")
        XCTAssertTrue(ids("淘").contains(taobao))
    }

    /// 大 is in both 大众点评 and 大眾點評: what goes in is the name in Poki's language.
    func testATieGoesToTheNameInPokisLanguage() {
        let saved = AppLocalization.shared.preference
        defer { AppLocalization.shared.preference = saved }
        let dianping = "com.dianping.dpscope"
        for (language, expected) in [("zh-Hant", "大眾點評"), ("zh-Hans", "大众点评"), ("en", "大众点评")] {
            AppLocalization.shared.preference = language
            let match = MentionSearch.matches("大", pending: false, explicit: false).first { $0.capsule.id == dianping }
            XCTAssertEqual(match?.insert, expected, language)
        }
    }

    func testAtStartsAnExplicitQuery() {
        let found = MentionSearch.query(before: "ask @No", pendingStart: nil)
        XCTAssertEqual(found?.text, "No")
        XCTAssertEqual(found?.start, 4)
        XCTAssertEqual(found?.explicit, true)
        // An address is not a mention.
        XCTAssertNil(MentionSearch.query(before: "mail@No", pendingStart: nil))
        XCTAssertNil(MentionSearch.query(before: "mail@Not", pendingStart: nil))
    }

    func testEmailsDomainsAndURLsDoNotTriggerMentionCandidates() {
        let suppressedInputs = [
            // Required email, URL, and dotted domain truth-table negatives.
            "user@example.com",
            "foo.bar@trip.com",
            "hello@wecom.cn",
            "https://example.com",
            "www.trip.com/hotels",
            "example.org",
            "sub.domain.io",
            // In-sentence and in-progress variants (verifies lexical rules, not a .com blocklist).
            "send to user@example.com",
            "contact foo.bar@trip",
            "reply to hello@wecom",
            "open https://wecom.cn",
            "check https://trip.com/hotels",
            "visit www.trip",
            "visit www.trip.com",
            "browse sub.wecom.io",
            "open trip.travel",
            "see localhost:3000/wecom",
            "mailto:user@example.com",
            "mailto:wecom",
            "https://en.wikipedia.org/wiki/Foo_(trip)",
            "https://example.com/@wecom",
            "https://[2001:db8::1]/(@wecom",
            "https://[2001:db8::1]/(@wecom)",
            "https://user@[2001:db8::1]/(@wecom",
            "https://user@[2001:db8::1]/(@wecom)",
            "https://user;tag@localhost/(@wecom",
            "https://user;tag@[2001:db8::1]/(@wecom",
            "https://user(foo)@localhost/(@wecom",
            "https://user(foo)@[2001:db8::1]/(@wecom",
            "https://例子.中国/(@wecom",
            "https://例子.携程.中国",
            "https://abc例子.cn/(@wecom",
            "https://abc例子.cn/(@wecom)",
            "url=https://example.com/(@wecom",
            "url=https://example.com/(@wecom)",
            "URL:https://example.com/(@wecom",
            "link=https://例子.中国/(@wecom",
            "例子.携程.中国",
            "例子.中国/(@wecom",
            "user@例子.携程.中国",
            "www.trip.com/@trip",
            "Check @acme.example",
            "Check @Acme.中国",
            "@Acme.携程",
            "@携程.cn",
            "@wecom/file",
            "@wecom/文件",
            "@wecom/文件/携程",
            "@Acme/目录",
            "@wecom/📁",
            "\"hello\"@wecom",
            "https://携程.cn",
            "folder/wecom",
            "folder/(@wecom",
            "folder/(@wecom)",
            "folder/携程",
            "folder/@携程",
            "folder/目录/携程",
            "目录/(@wecom",
            "目录/(@wecom)",
            "目录/@携程",
            "目录/携程",
            "/@企业微信",
            "user@例子wecom",
            "user@例子weco",
            "user@例子Trip.com",
            "wecom'foo@example.com",
            "wecom'foo/@example.com",
            "\"hello @wecom\"@example.com",
            "发给user@example.com",
            "打开https://example.com",
            "打开www.trip.com/hotels",
        ]
        for input in suppressedInputs {
            XCTAssertNil(MentionSearch.query(before: input, pendingStart: nil), "Expected nil query for: \(input)")
        }

        // Caret inside an existing email, URL, or dotted domain token must also suppress candidates.
        let midTokenCases: [(before: String, after: String)] = [
            ("wecom", ".cn"),
            ("user@trip", ".com"),
            ("www.trip", ".com/hotels"),
            ("sub.wecom", ".io"),
            ("Check @acme", ".example"),
            ("send to user@example", ".com via wecom"),
            // RFC 5322 email local-part punctuation and quoted local parts.
            ("wecom", "!@example.com"),
            ("wecom", "'foo@example.com"),
            ("wecom", "'foo/@example.com"),
            ("foo$bar@trip", ".com"),
            ("\"wecom", "\"@example.com"),
            ("\"@wecom", "\"@example.com"),
            ("\"hello @wecom", "\"@example.com"),
            // Internationalized emails and domains containing CJK app names.
            ("user@携程", ".cn"),
            ("user@携程", ""),
            ("https://携程", ".cn"),
            ("https://携程", ""),
            ("https://例子.携程", ".中国"),
            ("https://例子.携程", ""),
            ("例子.携程", ".中国"),
            ("user@例子.携程", ".中国"),
            ("www.携程", ".cn"),
            ("携程", "@example.com"),
            ("携程", ".cn"),
            ("\"携程", "\"@example.com"),
            ("@携程", ".cn"),
            // Caret splitting a combining-mark grapheme cluster must safely return nil.
            ("e", "\u{0301} wecom"),
        ]
        for (before, after) in midTokenCases {
            XCTAssertNil(
                MentionSearch.query(before: before, after: after, pendingStart: nil),
                "Expected nil query for caret split: \(before)|\(after)"
            )
        }

        // Pending IME composition inside an email, URL, or mid-word split must not trigger candidates.
        XCTAssertNil(MentionSearch.query(before: "user@example.com", pendingStart: 13))
        XCTAssertNil(MentionSearch.query(before: "user@tao", pendingStart: 5))
        XCTAssertNil(MentionSearch.query(before: "user@例子携程", pendingStart: 7))
        XCTAssertNil(MentionSearch.query(before: "user@例子tb", pendingStart: 7))
        XCTAssertNil(MentionSearch.query(before: "https://example.com", pendingStart: 16))
        XCTAssertNil(MentionSearch.query(before: "wec", after: "om", pendingStart: 0))
    }

    func testStandaloneWordsExplicitMentionsChineseAppsAndPostEmailWordsStillTrigger() throws {
        let wecomID = "com.tencent.ww"
        let tripID = "ctrip.com"

        // Standalone Latin words at start of input or after whitespace.
        for (input, expectedText, expectedStart, expectedID) in [
            ("wecom", "wecom", 0, wecomID),
            ("open wecom", "wecom", 5, wecomID),
            ("trip", "trip", 0, tripID),
            ("open trip", "trip", 5, tripID),
            ("send to user@example.com via wecom", "wecom", 29, wecomID),
            ("check https://example.com in trip", "trip", 29, tripID),
            ("send to user@example.com,wecom", "wecom", 25, wecomID),
        ] {
            let query = try XCTUnwrap(MentionSearch.query(before: input, pendingStart: nil), input)
            XCTAssertEqual(query.text, expectedText, input)
            XCTAssertEqual(query.start, expectedStart, input)
            XCTAssertEqual(query.explicit, false, input)
            XCTAssertTrue(ids(query.text, pending: false, explicit: false).contains(expectedID), input)
        }

        // Caret immediately before trailing sentence punctuation still matches a standalone word.
        let beforePeriod = try XCTUnwrap(MentionSearch.query(before: "wecom", after: ".", pendingStart: nil))
        XCTAssertEqual(beforePeriod.text, "wecom")
        XCTAssertEqual(beforePeriod.explicit, false)

        // Explicit @mentions at start, after whitespace, after wrappers, and after an email.
        for (input, expectedText, expectedStart, expectedID) in [
            ("@wecom", "wecom", 0, wecomID),
            ("ask @wecom", "wecom", 4, wecomID),
            ("@trip", "trip", 0, tripID),
            ("ask @trip", "trip", 4, tripID),
            ("(@wecom", "wecom", 1, wecomID),
            ("send to user@example.com via @wecom", "wecom", 29, wecomID),
        ] {
            let query = try XCTUnwrap(MentionSearch.query(before: input, pendingStart: nil), input)
            XCTAssertEqual(query.text, expectedText, input)
            XCTAssertEqual(query.start, expectedStart, input)
            XCTAssertEqual(query.explicit, true, input)
            XCTAssertTrue(ids(query.text, pending: false, explicit: true).contains(expectedID), input)
        }

        // Standalone Chinese app names still match, including after an email address.
        for (input, expectedID) in [
            ("携程", tripID),
            ("打开携程", tripID),
            ("企业微信", wecomID),
            ("打开企业微信", wecomID),
            ("发给 user@example.com 后打开携程", tripID),
            ("发给user@example.com后打开携程", tripID),
        ] {
            let query = try XCTUnwrap(MentionSearch.query(before: input, pendingStart: nil), input)
            XCTAssertEqual(query.explicit, false, input)
            XCTAssertTrue(ids(query.text, pending: false, explicit: false).contains(expectedID), input)
        }
    }

    func testInputMentionQueryAndSendTimeConnectorParsingStayConsistent() throws {
        _ = MCPConnectors.shared
        let savedCapsules = ConnectorCapsules.current
        let suite = "MentionParity-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            ConnectorCapsules.set(savedCapsules)
        }

        let store = MCPConnectors(defaults: defaults, publishCapsules: false)
        var wecomConnector = MCPConnector(
            id: "custom-wecom", name: "WeCom", url: "https://wecom.example.com/mcp",
            sign: .oauth, symbol: "puzzlepiece.extension", custom: true
        )
        wecomConnector.signInWhenNeeded = true
        var tripConnector = MCPConnector(
            id: "custom-trip", name: "Trip", url: "https://trip.example.com/mcp",
            sign: .oauth, symbol: "puzzlepiece.extension", custom: true
        )
        tripConnector.signInWhenNeeded = true
        var cjkConnector = MCPConnector(
            id: "custom-cjk-trip", name: "携程", url: "https://cjk-trip.example.com/mcp",
            sign: .oauth, symbol: "puzzlepiece.extension", custom: true
        )
        cjkConnector.signInWhenNeeded = true
        store.addCustom(wecomConnector)
        store.addCustom(tripConnector)
        store.addCustom(cjkConnector)

        ConnectorCapsules.set([
            AppCapsule(id: ConnectorCapsules.prefix + wecomConnector.id, names: ["@WeCom"], symbol: wecomConnector.symbol),
            AppCapsule(id: ConnectorCapsules.prefix + tripConnector.id, names: ["@Trip"], symbol: tripConnector.symbol),
            AppCapsule(id: ConnectorCapsules.prefix + cjkConnector.id, names: ["@携程"], symbol: cjkConnector.symbol),
        ])

        let negativeParityCases = [
            "user@example.com",
            "foo.bar@trip.com",
            "hello@wecom.cn",
            "https://example.com/@wecom",
            "https://[2001:db8::1]/(@wecom",
            "https://[2001:db8::1]/(@wecom)",
            "https://user@[2001:db8::1]/(@wecom",
            "https://user@[2001:db8::1]/(@wecom)",
            "https://user;tag@localhost/(@wecom)",
            "https://user;tag@[2001:db8::1]/(@wecom)",
            "https://user(foo)@localhost/(@wecom)",
            "https://user(foo)@[2001:db8::1]/(@wecom)",
            "https://例子.中国/(@wecom)",
            "https://例子.携程.中国",
            "https://abc例子.cn/(@wecom",
            "https://abc例子.cn/(@wecom)",
            "url=https://example.com/(@wecom",
            "url=https://example.com/(@wecom)",
            "URL:https://example.com/(@wecom)",
            "link=https://例子.中国/(@wecom)",
            "例子.携程.中国",
            "例子.中国/(@wecom)",
            "user@例子.携程.中国",
            "www.trip.com/@trip",
            "Check @wecom.cn",
            "Check @trip.com",
            "Check @wecom.中国",
            "@wecom.携程",
            "@wecom/file",
            "@wecom/文件",
            "@wecom/文件/携程",
            "@wecom/📁",
            "\"hello\"@wecom",
            "\"@wecom\"@example.com",
            "\"hello @wecom\"@example.com",
            "wecom!@example.com",
            "wecom'foo@example.com",
            "wecom'foo/@example.com",
            "folder/wecom",
            "folder/(@wecom",
            "folder/(@wecom)",
            "folder/携程",
            "folder/@携程",
            "folder/目录/携程",
            "目录/(@wecom",
            "目录/(@wecom)",
            "目录/@携程",
            "目录/携程",
            "/@企业微信",
            "user@例子wecom",
            "user@例子weco",
            "user@例子Trip.com",
        ]
        for input in negativeParityCases {
            XCTAssertNil(MentionSearch.query(before: input, pendingStart: nil), "Live query should ignore: \(input)")
            XCTAssertNil(
                AppPickerCatalog.mentionState(input: input, mentionReady: true, adding: false, language: .english, dynamicApps: []),
                "Picker mentionState should ignore: \(input)"
            )
            let capsuleIDs = CapsuleText.segments(input).compactMap { segment -> String? in
                if case .app(let capsule, _) = segment { return capsule.id }
                return nil
            }
            XCTAssertTrue(capsuleIDs.isEmpty, "Capsule segmentation should ignore: \(input) (got \(capsuleIDs))")
            XCTAssertTrue(
                ConnectorTools.mentioned(in: input, store: store).deferredConnectors.isEmpty,
                "Send-time parser should ignore: \(input)"
            )
        }

        let positiveParityCases: [(input: String, expectedConnectorID: String)] = [
            ("@wecom", wecomConnector.id),
            ("@trip", tripConnector.id),
            ("send to user@example.com via @wecom", wecomConnector.id),
            ("Ask (@trip", tripConnector.id),
            ("Type \"@wecom", wecomConnector.id),
        ]
        for (input, expectedID) in positiveParityCases {
            let query = try XCTUnwrap(MentionSearch.query(before: input, pendingStart: nil), input)
            XCTAssertTrue(query.explicit, input)
            XCTAssertTrue(
                ids(query.text, pending: false, explicit: true).contains(ConnectorCapsules.prefix + expectedID),
                input
            )
            XCTAssertNotNil(
                AppPickerCatalog.mentionState(input: input, mentionReady: true, adding: false, language: .english, dynamicApps: []),
                "Picker mentionState should trigger for: \(input)"
            )
            let capsuleIDs = CapsuleText.segments(input).compactMap { segment -> String? in
                if case .app(let capsule, _) = segment { return capsule.id }
                return nil
            }
            XCTAssertTrue(capsuleIDs.contains(ConnectorCapsules.prefix + expectedID), "Capsule should match: \(input)")
            XCTAssertEqual(ConnectorTools.mentioned(in: input, store: store).deferredConnectors, [expectedID], input)
        }
    }

    func testConnectorCapsuleReadsBackAsWritten() {
        ConnectorCapsules.set([AppCapsule(id: ConnectorCapsules.prefix + "notion", names: ["@Notion"], symbol: "doc.text")])
        defer { ConnectorCapsules.set([]) }
        let segments = CapsuleText.segments("find it in @Notion please")
        XCTAssertTrue(segments.contains { if case .app(let app, "@Notion") = $0 { app.isConnector } else { false } })
        XCTAssertEqual(ids("Not", explicit: true).first, ConnectorCapsules.prefix + "notion")
    }

    func testPickedEverydayNameBecomesACapsuleMidSentence() {
        XCTAssertFalse(CapsuleText.segments("我想看设置").contains { if case .app = $0 { true } else { false } })
        CapsuleText.confirm("设置")
        defer { CapsuleText.forgetConfirmed() }
        XCTAssertTrue(CapsuleText.segments("我想看设置").contains { if case .app = $0 { true } else { false } })
    }

    func testNamedConnectorMentionDoesNotEnableOtherAccounts() throws {
        try withNamedConnectorAccounts { store, work, personal in
            XCTAssertEqual(ConnectorTools.mentioned(in: "Search @NotionWork please", store: store).accounts, [work.id])
            XCTAssertEqual(ConnectorTools.mentioned(in: "Search @notionpersonal please", store: store).accounts, [personal.id])
        }
    }

    func testConnectorMentionDoesNotMatchAnUnknownHandlePrefix() throws {
        try withNamedConnectorAccounts { store, _, _ in
            XCTAssertTrue(ConnectorTools.mentioned(in: "Search @NotionUnknown please", store: store).accounts.isEmpty)
        }
    }

    func testGeneralAndSeparateNamedConnectorMentionsKeepAllRequestedAccounts() throws {
        try withNamedConnectorAccounts { store, work, personal in
            let both: Set<UUID> = [work.id, personal.id]
            XCTAssertEqual(ConnectorTools.mentioned(in: "Search @Notion please", store: store).accounts, both)
            XCTAssertEqual(ConnectorTools.mentioned(in: "Search @NotionWork and @NotionPersonal", store: store).accounts, both)
        }
    }

    private func withNamedConnectorAccounts(_ check: (MCPConnectors, MCPConnectorAccount, MCPConnectorAccount) -> Void) throws {
        _ = MCPConnectors.shared
        let capsules = ConnectorCapsules.current
        let suite = "ConnectorMentions-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            ConnectorCapsules.set(capsules)
        }
        let connector = try XCTUnwrap(MCPConnector.presets.first { $0.id == "notion" })
        var work = MCPConnectorAccount(id: UUID(), connector: connector.id, label: "Work")
        var personal = MCPConnectorAccount(id: UUID(), connector: connector.id, label: "Personal")
        work.automatic = false
        personal.automatic = false
        defaults.set(try JSONEncoder().encode([work, personal]), forKey: "connectors.accounts")
        check(MCPConnectors(defaults: defaults), work, personal)
    }

    func testConnectorToolNamesStayUniqueAndShort() {
        var taken = Set<String>()
        let first = ConnectorTools.uniqueName(prefix: "notion", tool: "search pages", taken: &taken)
        let second = ConnectorTools.uniqueName(prefix: "notion", tool: "search pages", taken: &taken)
        XCTAssertEqual(first, "notion__search_pages")
        XCTAssertNotEqual(first, second)
        let long = ConnectorTools.uniqueName(prefix: "notion", tool: String(repeating: "x", count: 100), taken: &taken)
        XCTAssertLessThanOrEqual(long.count, 64)
    }
}
