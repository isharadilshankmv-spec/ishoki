import XCTest
@testable import PokiCore

/// A press goes to where its element is when it is sent, not to where a read a moment before had it
/// (the owner, Dec 26 2026: sending a message pressed the keyboard's microphone key. The read after
/// the typing had Messages' Send button at the foot of the screen; the keyboard was back over that
/// place by the time of the tap).
final class AimedNowTests: XCTestCase {
    private func ref(_ text: String, _ type: String, _ name: String) -> Int? {
        let pattern = #"(?m)^\s*[~+]?\s*(\d+) "# + type + #" ""# + NSRegularExpression.escapedPattern(for: name)
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return Int(text[range])
    }

    private func taps(_ wda: FakeWDA) -> [(x: Double, y: Double)] {
        wda.bodies("POST /wda/tap").compactMap { body in
            guard let x = body["x"]?.double, let y = body["y"]?.double else { return nil }
            return (x, y)
        }
    }

    /// Messages with a message typed, as it was read right after the typing: no keyboard, the entry
    /// bar at the foot of the screen.
    private static let keyboardAway: [Node] = [
        Node("NavigationBar", "Drishty", [0, 50, 390, 44]),
        Node("StaticText", "Hehe good", [60, 300, 270, 40]),
        Node("TextView", "iMessage", [56, 790, 280, 36], value: "On my way"),
        Node("Button", "Send", [344, 792, 32, 32]),
    ]

    /// The same a moment later: the keyboard is back, the entry bar over it, and the keyboard's
    /// dictation key where the Send button was read.
    private static let keyboardBack: [Node] = [
        Node("NavigationBar", "Drishty", [0, 50, 390, 44]),
        Node("StaticText", "Hehe good", [60, 300, 270, 40]),
        Node("TextView", "iMessage", [56, 456, 280, 36], value: "On my way"),
        Node("Button", "Send", [344, 458, 32, 32]),
        Node("Keyboard", nil, [0, 500, 390, 344], [Node("Key", "space", [100, 740, 190, 40]), Node("Button", "Dictate", [338, 786, 44, 44])]),
    ]

    private func aged() async { try? await Task.sleep(nanoseconds: UInt64((Computer.aimTrust + 0.15) * 1e9)) }

    func testATapGoesToWhereTheButtonIsNowNotOntoTheDictationKeyThatTookItsPlace() async throws {
        let (core, wda, _) = makeCore()
        wda.tree(Self.keyboardAway, app: "Messages")
        let look = await core.call("look", [:])
        let send = try XCTUnwrap(ref(look.text, "Button", "Send"), look.text)
        await aged()
        wda.tree(Self.keyboardBack, app: "Messages")
        let result = await core.call("do", ["actions": [["tap": .number(Double(send))]]])
        XCTAssertFalse(result.isError, result.text)
        let sent = taps(wda)
        XCTAssertEqual(sent.count, 1, result.text)
        let p = try XCTUnwrap(sent.first, result.text)
        XCTAssertEqual(p.x, 360, accuracy: 0.6, result.text)
        XCTAssertEqual(p.y, 474, accuracy: 0.6, "the tap went to y \(p.y); the dictation key is at 786 to 830. \(result.text)")
        XCTAssertTrue(result.text.contains("touched where it is now"), result.text)
    }

    func testATapByPointMovesWithItsElement() async throws {
        let (core, wda, _) = makeCore()
        wda.tree(Self.keyboardAway, app: "Messages")
        _ = await core.call("look", [:])
        await aged()
        wda.tree(Self.keyboardBack, app: "Messages")
        let result = await core.call("do", ["actions": [["tap": [.number(362), .number(810)]]]])
        XCTAssertFalse(result.isError, result.text)
        let p = try XCTUnwrap(taps(wda).first, result.text)
        XCTAssertEqual(p.x, 362, accuracy: 0.6, result.text)
        XCTAssertEqual(p.y, 476, accuracy: 0.6, result.text)
    }

    /// The button is gone and something else is where it was: nothing is sent, and the answer says what is there.
    func testNothingIsSentWhenSomethingElseIsWhereTheButtonWasAndItIsGone() async throws {
        let (core, wda, _) = makeCore()
        wda.tree(Self.keyboardAway, app: "Messages")
        let look = await core.call("look", [:])
        let send = try XCTUnwrap(ref(look.text, "Button", "Send"), look.text)
        await aged()
        wda.tree([
            Node("NavigationBar", "Drishty", [0, 50, 390, 44]),
            Node("TextView", "iMessage", [56, 456, 280, 36], value: ""),
            Node("Keyboard", nil, [0, 500, 390, 344], [Node("Key", "space", [100, 740, 190, 40]), Node("Button", "Dictate", [338, 786, 44, 44])]),
        ], app: "Messages")
        let result = await core.call("do", ["actions": [["tap": .number(Double(send))]]])
        XCTAssertTrue(taps(wda).isEmpty, "a tap was sent: \(taps(wda)). \(result.text)")
        XCTAssertTrue(result.text.contains("was not sent"), result.text)
        XCTAssertTrue(result.text.contains("Button \"Dictate\" is there now"), result.text)
    }

    /// Typed text makes the keyboard drop away for a moment: the read that follows the typing waits
    /// for it to come back, so the Send button is listed where it will be, and the tap that follows
    /// at once goes there.
    func testTheReadAfterTypedTextWaitsForTheKeyboardThatDroppedAway() async throws {
        let (core, wda, _) = makeCore()
        let typedAt = LockedBox<Double?>(nil)
        func root(_ nodes: [Node]) -> JSON {
            func json(_ n: Node) -> JSON {
                ["type": .string("XCUIElementType\(n.type)"), "label": n.label.map(JSON.string) ?? .null, "value": n.value.map(JSON.string) ?? .null, "rect": ["x": .number(n.frame[0]), "y": .number(n.frame[1]), "width": .number(n.frame[2]), "height": .number(n.frame[3])], "children": .array(n.children.map(json))]
            }
            return ["type": "XCUIElementTypeApplication", "label": "Messages", "rect": ["x": 0, "y": 0, "width": 390, "height": 844], "children": .array(nodes.map(json))]
        }
        let before: [Node] = [
            Node("NavigationBar", "Drishty", [0, 50, 390, 44]),
            Node("StaticText", "Hehe good", [60, 300, 270, 40]),
            Node("TextView", "iMessage", [56, 456, 280, 36], value: ""),
            Node("Button", "Dictate message", [344, 458, 32, 32]),
            Node("Keyboard", nil, [0, 500, 390, 344], [Node("Key", "space", [100, 740, 190, 40]), Node("Button", "Dictate", [338, 786, 44, 44])]),
        ]
        wda.set("GET /source") { _ in
            guard let at = typedAt.value else { return (200, ["value": root(before)]) }
            return (200, ["value": root(now() - at < 0.7 ? Self.keyboardAway : Self.keyboardBack)])
        }
        wda.set("POST /wda/keys") { _ in
            typedAt.value = now()
            return (200, ["value": .null])
        }
        let look = await core.call("look", [:])
        let field = try XCTUnwrap(ref(look.text, "TextView", "iMessage"), look.text)
        let typed = await core.call("do", ["actions": [["type": "On my way", "ref": .number(Double(field))]]])
        XCTAssertFalse(typed.isError, typed.text)
        XCTAssertTrue(typed.text.contains("Button \"Send\" [344,458,32,32]"), "the Send button was not listed over the keyboard: \(typed.text)")
        XCTAssertFalse(typed.text.contains("Button \"Send\" [344,792,32,32]"), typed.text)
        let send = try XCTUnwrap(ref(typed.text, "Button", "Send"), typed.text)
        let result = await core.call("do", ["actions": [["tap": .number(Double(send))]]])
        XCTAssertFalse(result.isError, result.text)
        let p = try XCTUnwrap(taps(wda).last, result.text)
        XCTAssertEqual(p.y, 474, accuracy: 0.6, result.text)
    }

    /// A read made just now is trusted: the tap goes as it always did, with no read before it.
    func testAFreshReadIsNotReadAgainBeforeTheTap() async throws {
        let (core, wda, _) = makeCore()
        wda.tree(Self.keyboardAway, app: "Messages")
        let look = await core.call("look", [:])
        let send = try XCTUnwrap(ref(look.text, "Button", "Send"), look.text)
        let readsBefore = wda.sent.filter { $0 == "GET /source" }.count
        let result = await core.call("do", ["actions": [["tap": .number(Double(send))]]])
        XCTAssertFalse(result.isError, result.text)
        let order = wda.sent
        let tapAt = try XCTUnwrap(order.firstIndex(of: "POST /wda/tap"), result.text)
        XCTAssertEqual(order[..<tapAt].filter { $0 == "GET /source" }.count, readsBefore, "a tree was read before the tap of a fresh read")
        let p = try XCTUnwrap(taps(wda).first, result.text)
        XCTAssertEqual(p.y, 808, accuracy: 0.6, result.text)
    }

    /// A page that does not make room for its keyboard: the button stands where it was read, and the
    /// keyboard that came up since is over it. Nothing is sent, and the answer says so.
    func testNothingIsSentWhenTheKeyboardCameUpOverAButtonThatStayedInPlace() async throws {
        let (core, wda, _) = makeCore()
        let page: [Node] = [
            Node("StaticText", "Sign in", [16, 120, 300, 30]),
            Node("TextField", "Email", [16, 200, 358, 44], value: "a@b.example"),
            Node("Button", "Continue", [16, 780, 358, 44]),
        ]
        wda.tree(page, app: "Shop")
        let look = await core.call("look", [:])
        let button = try XCTUnwrap(ref(look.text, "Button", "Continue"), look.text)
        await aged()
        wda.tree(page + [Node("Keyboard", nil, [0, 500, 390, 344], [Node("Key", "space", [100, 740, 190, 40]), Node("Button", "Dictate", [338, 786, 44, 44])])], app: "Shop")
        let result = await core.call("do", ["actions": [["tap": .number(Double(button))]]])
        XCTAssertTrue(taps(wda).isEmpty, "a tap was sent: \(taps(wda)). \(result.text)")
        XCTAssertTrue(result.text.contains("the keyboard came up since the screen was read"), result.text)
        XCTAssertTrue(result.text.contains("it is over Button \"Continue\" now"), result.text)
    }

    /// A key of the keyboard is where it was read: it is tapped (the keyboard does not hide its own keys).
    func testAKeyboardKeyInPlaceIsTapped() async throws {
        let (core, wda, _) = makeCore()
        wda.tree(Self.keyboardBack, app: "Messages")
        let look = await core.call("look", [:])
        let key = try XCTUnwrap(ref(look.text, "Key", "space"), look.text)
        await aged()
        let result = await core.call("do", ["actions": [["tap": .number(Double(key))]]])
        XCTAssertFalse(result.isError, result.text)
        let p = try XCTUnwrap(taps(wda).first, result.text)
        XCTAssertEqual(p.y, 760, accuracy: 0.6, result.text)
    }

    /// A screen that took long to read is not read once more before the tap: the tap goes as given.
    func testAScreenThatWasSlowToReadIsNotReadAgainBeforeTheTap() async throws {
        let (core, wda, _) = makeCore()
        wda.tree(Self.keyboardAway, app: "Messages")
        let slow = LockedBox(true)
        let reads = LockedBox(0)
        func root(_ nodes: [Node]) -> JSON {
            func json(_ n: Node) -> JSON {
                ["type": .string("XCUIElementType\(n.type)"), "label": n.label.map(JSON.string) ?? .null, "value": n.value.map(JSON.string) ?? .null, "rect": ["x": .number(n.frame[0]), "y": .number(n.frame[1]), "width": .number(n.frame[2]), "height": .number(n.frame[3])], "children": .array(n.children.map(json))]
            }
            return ["type": "XCUIElementTypeApplication", "label": "Messages", "rect": ["x": 0, "y": 0, "width": 390, "height": 844], "children": .array(nodes.map(json))]
        }
        wda.set("GET /source") { _ in
            reads.update { $0 += 1 }
            if slow.value { Thread.sleep(forTimeInterval: Computer.aimReadLimit + 0.1) }
            return (200, ["value": root(Self.keyboardAway)])
        }
        let look = await core.call("look", [:])
        let send = try XCTUnwrap(ref(look.text, "Button", "Send"), look.text)
        slow.value = false
        await aged()
        let readsBefore = reads.value
        let tapped = LockedBox<Int?>(nil)
        wda.set("POST /wda/tap") { _ in
            tapped.value = reads.value
            return (200, ["value": .null])
        }
        let result = await core.call("do", ["actions": [["tap": .number(Double(send))]]])
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(tapped.value, readsBefore, "a tree was read before the tap on a screen that took \(Computer.aimReadLimit + 0.1) s to read")
        let p = try XCTUnwrap(taps(wda).first, result.text)
        XCTAssertEqual(p.y, 808, accuracy: 0.6, result.text)
    }

    /// The element stands where it was read: one read to see so, and the tap goes there.
    func testAnElementStillInPlaceIsTappedWhereItWasRead() async throws {
        let (core, wda, _) = makeCore()
        wda.tree(Self.keyboardBack, app: "Messages")
        let look = await core.call("look", [:])
        let send = try XCTUnwrap(ref(look.text, "Button", "Send"), look.text)
        await aged()
        let result = await core.call("do", ["actions": [["tap": .number(Double(send))]]])
        XCTAssertFalse(result.isError, result.text)
        let p = try XCTUnwrap(taps(wda).first, result.text)
        XCTAssertEqual(p.y, 474, accuracy: 0.6, result.text)
        XCTAssertFalse(result.text.contains("touched where it is now"), result.text)
    }

    /// A control whose words run on where it stands (a countdown) is the same control.
    func testWordsThatChangedInPlaceDoNotHoldTheTap() async throws {
        let (core, wda, _) = makeCore()
        wda.tree([Node("StaticText", "Enter the code", [16, 120, 300, 30]), Node("Button", "Resend in 30 s", [16, 200, 358, 44])], app: "Shop")
        let look = await core.call("look", [:])
        let resend = try XCTUnwrap(ref(look.text, "Button", "Resend in 30 s"), look.text)
        await aged()
        wda.tree([Node("StaticText", "Enter the code", [16, 120, 300, 30]), Node("Button", "Resend in 28 s", [16, 200, 358, 44])], app: "Shop")
        let result = await core.call("do", ["actions": [["tap": .number(Double(resend))]]])
        XCTAssertFalse(result.isError, result.text)
        let p = try XCTUnwrap(taps(wda).first, result.text)
        XCTAssertEqual(p.y, 222, accuracy: 0.6, result.text)
    }

    /// Two alike and neither where it was read: which one was meant cannot be told, and another
    /// control is under the finger.
    func testTwoAlikeThatMovedAreNotGuessedBetween() async throws {
        let (core, wda, _) = makeCore()
        wda.tree([Node("Button", "Delete", [16, 200, 358, 44]), Node("Button", "Keep", [16, 300, 358, 44])], app: "Shop")
        let look = await core.call("look", [:])
        let delete = try XCTUnwrap(ref(look.text, "Button", "Delete"), look.text)
        await aged()
        wda.tree([Node("Button", "Keep", [16, 200, 358, 44]), Node("Button", "Delete", [16, 400, 358, 44]), Node("Button", "Delete", [16, 500, 358, 44])], app: "Shop")
        let result = await core.call("do", ["actions": [["tap": .number(Double(delete))]]])
        XCTAssertTrue(taps(wda).isEmpty, "a tap was sent: \(taps(wda)). \(result.text)")
        XCTAssertTrue(result.text.contains("Button \"Keep\" is there now"), result.text)
    }
}
