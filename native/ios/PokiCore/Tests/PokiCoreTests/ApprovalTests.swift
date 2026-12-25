import XCTest
@testable import PokiCore

final class BatchApprovalAndSensitivityTests: XCTestCase {
    private func messagesWDA(_ rows: [(String, String)]) -> FakeWDA {
        let wda = FakeWDA()
        wda.source(rows, app: "Messages")
        wda.set("GET /wda/activeAppInfo") { _ in
            (200, ["value": ["bundleId": "com.apple.MobileSMS", "name": "Messages"]])
        }
        return wda
    }

    /// A batch starting with an optional message send and ending with a mandatory payment must surface
    /// both reasons to the owner and mark `stopsWhenOff == false` so neither Never Ask nor auto-approval
    /// can bypass the tail payment.
    func testBatchTailPaymentInMessagingAppSurfacesPaymentReasonAndMandatoryFlag() async throws {
        let wda = messagesWDA([("Button", "Send"), ("Button", "Pay")])
        let (core, _, _) = makeCore(wda) { $0.approvalWait = 0 }
        _ = await core.call("look", [:])
        let result = await core.call("do", ["actions": [["tap": 1], ["tap": 2]]])
        XCTAssertTrue(result.text.contains("approval_required"), result.text)
        let pending = try XCTUnwrap(core.pendingApproval)
        XCTAssertFalse(pending.stopsWhenOff)
        XCTAssertTrue(pending.reason.contains("sending a message"), pending.reason)
        XCTAssertTrue(pending.reason.contains("a payment"), pending.reason)
        XCTAssertTrue(wda.bodies("POST /wda/tap").isEmpty)
    }

    /// When a batch triggers multiple distinct sensitive rules across send, payment, and dialog delete,
    /// the approval reason must consolidate every distinct sensitive reason instead of hiding tail rules.
    func testBatchConsolidatesAllDistinctSensitiveReasons() async throws {
        let wda = FakeWDA()
        wda.set("GET /wda/activeAppInfo") { _ in
            (200, ["value": ["bundleId": "com.apple.MobileSMS", "name": "Messages"]])
        }
        wda.tree([
            Node("Button", "Send", [16, 100, 358, 44]),
            Node("Button", "Pay", [16, 160, 358, 44]),
            Node("Alert", nil, [40, 300, 310, 180], [
                Node("StaticText", "Delete this thread?", [56, 320, 278, 44]),
                Node("Button", "Cancel", [56, 420, 130, 44]),
                Node("Button", "Delete", [204, 420, 130, 44]),
            ]),
        ], app: "Messages")
        let (core, _, _) = makeCore(wda) { $0.approvalWait = 0 }
        _ = await core.call("look", [:])
        let result = await core.call("do", ["actions": [["tap": 1], ["tap": 2], ["tap": 5]]])
        XCTAssertTrue(result.text.contains("approval_required"), result.text)
        let pending = try XCTUnwrap(core.pendingApproval)
        XCTAssertFalse(pending.stopsWhenOff)
        XCTAssertTrue(pending.reason.contains("sending a message"), pending.reason)
        XCTAssertTrue(pending.reason.contains("a payment"), pending.reason)
        XCTAssertTrue(pending.reason.contains("deleting"), pending.reason)
        XCTAssertTrue(wda.bodies("POST /wda/tap").isEmpty)
    }

    /// Under Never Ask, an optional leading send may run, but a mandatory payment later in the batch
    /// must still stop for owner confirmation with `stopsWhenOff == false`.
    func testBatchTailPaymentStillBlocksUnderNeverAsk() async throws {
        let wda = messagesWDA([("Button", "Send"), ("Button", "Pay")])
        let (core, _, _) = makeCore(wda) {
            $0.approvalWait = 0
            $0.approvalMode = { .off }
        }
        _ = await core.call("look", [:])
        let result = await core.call("do", ["actions": [["tap": 1], ["tap": 2]]])
        XCTAssertTrue(result.text.contains("approval_required"), result.text)
        let pending = try XCTUnwrap(core.pendingApproval)
        XCTAssertFalse(pending.stopsWhenOff)
        XCTAssertTrue(pending.reason.contains("a payment"), pending.reason)
        XCTAssertEqual(wda.bodies("POST /wda/tap").count, 1)
    }

    func testJapaneseKoreanAndSpanishPaymentKeywordsRequireApproval() {
        let rules = SensitivityRules()
        let shop = Foreground(bundleID: "com.example.shop", name: "Shop")

        let paymentLabels = [
            // Chinese compound labels containing method/settings nouns must remain guarded
            "使用此方法付款", "設定自動付款", "确认付款方法",
            // Japanese (including compound labels mentioning payment methods)
            "今すぐ支払う", "支払い", "決済する", "購入する", "送金する", "振込", "注文を確定", "定期購入", "支払い方法を保存して購入",
            // Korean (including compound labels mentioning payment methods)
            "결제하기", "송금하기", "이체하기", "구매하기", "주문하기", "구독하기", "이 결제 수단으로 결제하기",
            // Spanish (including compound labels mentioning payment methods)
            "Pagar ahora", "Confirmar pago", "Comprar", "Suscribirse", "Transferir", "Enviar dinero", "Realizar pedido", "Pagar y guardar métodos de pago",
        ]
        for label in paymentLabels {
            let button = Element(type: "Button", label: label, value: nil, identifier: nil,
                                 frame: Rect(x: 16, y: 700, width: 358, height: 44), depth: 1, node: 2, end: 2)
            let why = rules.reason(touching: button, typing: false, app: shop, secureOnScreen: false, in: [button])
            XCTAssertTrue(why?.hasPrefix("a payment") == true, "Expected payment approval for \(label), got \(why ?? "nil")")
        }

        // Harmless history / browsing / settings labels in those languages must remain allowed.
        for safeLabel in [
            "注文履歴", "購入履歴", "支払履歴", "支払い方法", "支払い設定",
            "주문 내역", "결제 내역", "결제 수단", "결제 설정",
            "Historial de pedidos", "Métodos de pago", "Historial de pagos", "Detalles del artículo", "Apagar",
        ] {
            let button = Element(type: "Button", label: safeLabel, value: nil, identifier: nil,
                                 frame: Rect(x: 16, y: 200, width: 200, height: 44), depth: 1, node: 2, end: 2)
            XCTAssertNil(rules.reason(touching: button, typing: false, app: shop, secureOnScreen: false, in: [button]), safeLabel)
        }

        // Visible navigation buttons whose camelCase identifiers contain payment words must not false-positive.
        for (visibleLabel, identifier) in [
            ("History", "paymentHistoryButton"),
            ("Settings", "paymentSettings"),
            ("History", "purchaseHistory"),
        ] {
            let button = Element(type: "Button", label: visibleLabel, value: nil, identifier: identifier,
                                 frame: Rect(x: 16, y: 200, width: 200, height: 44), depth: 1, node: 2, end: 2)
            XCTAssertNil(rules.reason(touching: button, typing: false, app: shop, secureOnScreen: false, in: [button]), "\(visibleLabel) / \(identifier)")
        }

        // Generic visible labels paired with payment or deletion action identifiers must still require approval.
        let confirmPay = Element(type: "Button", label: "Confirm", value: nil, identifier: "confirmPaymentButton",
                                 frame: Rect(x: 16, y: 700, width: 358, height: 44), depth: 1, node: 2, end: 2)
        XCTAssertTrue(rules.reason(touching: confirmPay, typing: false, app: shop, secureOnScreen: false, in: [confirmPay])?.hasPrefix("a payment") == true)

        let menu = Element(type: "Menu", label: nil, value: nil, identifier: nil,
                           frame: Rect(x: 160, y: 200, width: 200, height: 120), depth: 1, node: 2, end: 3)
        let okDelete = Element(type: "MenuItem", label: "OK", value: nil, identifier: "deleteButton",
                               frame: Rect(x: 160, y: 244, width: 200, height: 44), depth: 2, node: 3, end: 3)
        XCTAssertTrue(rules.reason(touching: okDelete, typing: false, app: shop, secureOnScreen: false, in: [menu, okDelete])?.hasPrefix("deleting") == true)
    }

    func testJapaneseKoreanAndSpanishDeletionSendingAndCallingKeywordsRequireApproval() {
        let rules = SensitivityRules()
        let messages = Foreground(bundleID: "com.apple.MobileSMS", name: "Messages")

        let deletionCases: [(dialogPrompt: String, cancel: String, delete: String)] = [
            ("本当に削除しますか？", "キャンセル", "削除"),
            ("すべて消去してよろしいですか？", "キャンセル", "消去"),
            ("정말 삭제하시겠습니까?", "취소", "삭제"),
            ("데이터를 모두 초기화할까요?", "취소", "초기화"),
            ("¿Seguro que quieres eliminar esto?", "Cancelar", "Eliminar"),
            ("¿Confirmar borrar todo permanentemente?", "Cancelar", "Borrar todo"),
        ]
        for item in deletionCases {
            let container = Element(type: "Other", label: nil, value: nil, identifier: nil,
                                    frame: Rect(x: 40, y: 300, width: 310, height: 180), depth: 1, node: 2, end: 5)
            let prompt = Element(type: "StaticText", label: item.dialogPrompt, value: nil, identifier: nil,
                                 frame: Rect(x: 56, y: 320, width: 278, height: 44), depth: 2, node: 3, end: 3)
            let cancel = Element(type: "Button", label: item.cancel, value: nil, identifier: nil,
                                 frame: Rect(x: 56, y: 420, width: 130, height: 44), depth: 2, node: 4, end: 4)
            let deleteBtn = Element(type: "Button", label: item.delete, value: nil, identifier: nil,
                                    frame: Rect(x: 204, y: 420, width: 130, height: 44), depth: 2, node: 5, end: 5)
            let why = rules.reason(touching: deleteBtn, typing: false, app: messages, secureOnScreen: false,
                                   in: [container, prompt, cancel, deleteBtn])
            XCTAssertTrue(why?.hasPrefix("deleting") == true, "Expected delete approval for \(item.delete), got \(why ?? "nil")")
        }

        for sendLabel in ["送信", "投稿", "返信", "보내기", "전송", "답장", "Enviar", "Publicar", "Responder"] {
            let btn = Element(type: "Button", label: sendLabel, value: nil, identifier: nil,
                              frame: Rect(x: 300, y: 760, width: 74, height: 40), depth: 1, node: 2, end: 2)
            let why = rules.reason(touching: btn, typing: false, app: messages, secureOnScreen: false, in: [btn])
            XCTAssertTrue(why?.hasPrefix("sending a message") == true, "Expected send approval for \(sendLabel), got \(why ?? "nil")")
        }

        for callLabel in ["発信", "通話", "통화", "전화 걸기", "Llamar"] {
            let btn = Element(type: "Button", label: callLabel, value: nil, identifier: nil,
                              frame: Rect(x: 16, y: 300, width: 160, height: 44), depth: 1, node: 2, end: 2)
            let why = rules.reason(touching: btn, typing: false, app: Foreground(bundleID: "com.example.contacts", name: "Contacts"),
                                   secureOnScreen: false, in: [btn])
            XCTAssertTrue(why?.hasPrefix("a call") == true, "Expected call approval for \(callLabel), got \(why ?? "nil")")
        }
    }

    func testExpandedFinancialAndPaymentAppsAreGuardedCaseInsensitively() {
        let rules = SensitivityRules()
        let offRules = rules.asked(.off)
        // Bundle identifiers verified against Apple's iTunes Lookup catalog.
        let bundles = [
            "com.apple.Passbook",
            "com.alipay.iphoneclient",
            "COM.ALIPAY.IPHONECLIENT",
            "com.yourcompany.PPClient",
            "net.kortina.labs.Venmo",
            "com.squareup.cash",
            "com.chase",
            "com.bankofamerica.BofA",
            "com.wf.mobilebanking",
            "com.citigroup.citimobile",
            "com.capitalone.enterprisemobilebanking",
            "com.revolut.revolut",
            "com.transferwise.Transferwise",
            "jp.pay2.app.ios",
            "com.kakaopay.payapp.store",
            "com.vivarepublica.cash",
            "com.vilcsak.bitcoin2",
            "com.robinhood.release.Robinhood",
        ]
        let neutralButton = Element(type: "Button", label: "Continue", value: nil, identifier: nil,
                                    frame: Rect(x: 16, y: 700, width: 358, height: 44), depth: 1, node: 2, end: 2)
        for bundle in bundles {
            XCTAssertTrue(rules.isGuardedApp(bundle), bundle)
            let app = Foreground(bundleID: bundle, name: nil)
            XCTAssertTrue(rules.reason(touching: neutralButton, typing: false, app: app, secureOnScreen: false, in: [neutralButton])?.hasPrefix("input in") == true, bundle)
            XCTAssertTrue(offRules.reason(touching: neutralButton, typing: false, app: app, secureOnScreen: false, in: [neutralButton])?.hasPrefix("input in") == true, "Never Ask must not disable \(bundle)")
        }
    }

    func testTextlessButtonWithSensitiveIdentifierRequiresApproval() {
        let rules = SensitivityRules()
        let shop = Foreground(bundleID: "com.example.shop", name: "Shop")
        let messages = Foreground(bundleID: "com.apple.MobileSMS", name: "Messages")

        for identifier in ["payButton", "confirmPaymentBtn", "place_order_button", "send_money_cta", "btnPagar", "決済ボタン", "결제버튼"] {
            let btn = Element(type: "Button", label: nil, value: nil, identifier: identifier,
                              frame: Rect(x: 16, y: 700, width: 64, height: 44), depth: 1, node: 2, end: 2)
            let why = rules.reason(touching: btn, typing: false, app: shop, secureOnScreen: false, in: [btn])
            XCTAssertTrue(why?.hasPrefix("a payment") == true, "Expected payment approval for identifier \(identifier), got \(why ?? "nil")")
        }

        let alert = Element(type: "Alert", label: nil, value: nil, identifier: nil,
                            frame: Rect(x: 40, y: 300, width: 310, height: 180), depth: 1, node: 2, end: 3)
        for identifier in ["deleteButton", "btn_delete_all", "btnEliminar", "削除ボタン"] {
            let btn = Element(type: "Button", label: "", value: nil, identifier: identifier,
                              frame: Rect(x: 204, y: 420, width: 64, height: 44), depth: 2, node: 3, end: 3)
            let why = rules.reason(touching: btn, typing: false, app: shop, secureOnScreen: false, in: [alert, btn])
            XCTAssertTrue(why?.hasPrefix("deleting") == true, "Expected delete approval for identifier \(identifier), got \(why ?? "nil")")
        }

        let sendIcon = Element(type: "Button", label: nil, value: nil, identifier: "sendMessageBtn",
                               frame: Rect(x: 330, y: 760, width: 44, height: 44), depth: 1, node: 2, end: 2)
        XCTAssertTrue(rules.reason(touching: sendIcon, typing: false, app: messages, secureOnScreen: false, in: [sendIcon])?.hasPrefix("sending a message") == true)

        let callIcon = Element(type: "Button", label: nil, value: nil, identifier: "callContactButton",
                               frame: Rect(x: 330, y: 200, width: 44, height: 44), depth: 1, node: 2, end: 2)
        XCTAssertTrue(rules.reason(touching: callIcon, typing: false, app: shop, secureOnScreen: false, in: [callIcon])?.hasPrefix("a call") == true)

        // Benign identifiers must not trigger false positives.
        for benign in ["repaymentInfoBtn", "displayBrightnessBtn", "buy1", "1pay", "closeIcon"] {
            let btn = Element(type: "Button", label: nil, value: nil, identifier: benign,
                              frame: Rect(x: 16, y: 100, width: 44, height: 44), depth: 1, node: 2, end: 2)
            XCTAssertNil(rules.reason(touching: btn, typing: false, app: shop, secureOnScreen: false, in: [btn]), benign)
        }
    }

    /// Tapping coordinates of an icon-only button omitted from `listable` (empty label, non-empty
    /// sensitive identifier) must still be caught by approval checks before any touch is sent.
    func testCoordinateTapOnTextlessSensitiveIdentifierButtonRequiresApproval() async throws {
        let wda = FakeWDA()
        wda.set("GET /wda/activeAppInfo") { _ in
            (200, ["value": ["bundleId": "com.example.shop", "name": "Shop"]])
        }
        let root: JSON = [
            "type": "XCUIElementTypeApplication",
            "label": "Shop",
            "rect": ["x": 0, "y": 0, "width": 390, "height": 844],
            "children": [
                [
                    "type": "XCUIElementTypeStaticText",
                    "label": "Cart total $19.99",
                    "rect": ["x": 16, "y": 120, "width": 358, "height": 40],
                    "children": [],
                ],
                [
                    "type": "XCUIElementTypeButton",
                    "label": "",
                    "name": "payButton",
                    "rect": ["x": 16, "y": 740, "width": 358, "height": 48],
                    "children": [],
                ],
            ],
        ]
        wda.set("GET /source") { _ in (200, ["value": root]) }

        let (core, _, _) = makeCore(wda) { $0.approvalWait = 0 }
        _ = await core.call("look", [:])
        let result = await core.call("do", ["actions": [["tap": [195, 764]]]])
        XCTAssertTrue(result.text.contains("approval_required"), result.text)
        let pending = try XCTUnwrap(core.pendingApproval)
        XCTAssertFalse(pending.stopsWhenOff)
        XCTAssertTrue(pending.reason.contains("a payment"), pending.reason)
        XCTAssertTrue(wda.bodies("POST /wda/tap").isEmpty)
    }

    /// A visible payment button containing a smaller decorative child icon (with an unrelated
    /// accessibility identifier and no text) must never have its payment approval masked by the icon.
    func testCoordinateTapOnLabeledPayButtonWithDecorativeChildIconStillRequiresApproval() async throws {
        for includeIcon in [false, true] {
            let wda = FakeWDA()
            wda.set("GET /wda/activeAppInfo") { _ in
                (200, ["value": ["bundleId": "com.example.shop", "name": "Shop"]])
            }
            let iconChild: [JSON] = includeIcon ? [[
                "type": "XCUIElementTypeImage",
                "label": "",
                "name": "cart_icon",
                "rect": ["x": 180, "y": 752, "width": 24, "height": 24],
                "children": [],
            ]] : []
            let root: JSON = [
                "type": "XCUIElementTypeApplication",
                "label": "Shop",
                "rect": ["x": 0, "y": 0, "width": 390, "height": 844],
                "children": [
                    [
                        "type": "XCUIElementTypeButton",
                        "label": "Pay",
                        "name": "checkout_cta",
                        "rect": ["x": 16, "y": 740, "width": 358, "height": 48],
                        "children": .array(iconChild),
                    ],
                ],
            ]
            wda.set("GET /source") { _ in (200, ["value": root]) }

            let (core, _, _) = makeCore(wda) { $0.approvalWait = 0 }
            let look = await core.call("look", [:])
            XCTAssertTrue(look.text.contains("Pay"), look.text)
            let result = await core.call("do", ["actions": [["tap": [192, 764]]]])
            XCTAssertTrue(result.text.contains("approval_required"), "includeIcon=\(includeIcon): \(result.text)")
            let pending = try XCTUnwrap(core.pendingApproval, "includeIcon=\(includeIcon)")
            XCTAssertFalse(pending.stopsWhenOff, "includeIcon=\(includeIcon)")
            XCTAssertTrue(pending.reason.contains("a payment"), "includeIcon=\(includeIcon): \(pending.reason)")
            XCTAssertTrue(wda.bodies("POST /wda/tap").isEmpty, "includeIcon=\(includeIcon)")
        }
    }

    /// A textless sensitive icon button containing a smaller decorative child image must still be
    /// caught when tapped at the child image's coordinates.
    func testCoordinateTapOnTextlessPayButtonWithDecorativeChildImageRequiresApproval() async throws {
        let wda = FakeWDA()
        wda.set("GET /wda/activeAppInfo") { _ in
            (200, ["value": ["bundleId": "com.example.shop", "name": "Shop"]])
        }
        let root: JSON = [
            "type": "XCUIElementTypeApplication",
            "label": "Shop",
            "rect": ["x": 0, "y": 0, "width": 390, "height": 844],
            "children": [
                [
                    "type": "XCUIElementTypeButton",
                    "label": "",
                    "name": "payButton",
                    "rect": ["x": 16, "y": 740, "width": 358, "height": 48],
                    "children": [
                        [
                            "type": "XCUIElementTypeImage",
                            "label": "",
                            "name": "decorative_glyph",
                            "rect": ["x": 180, "y": 752, "width": 24, "height": 24],
                            "children": [],
                        ],
                    ],
                ],
            ],
        ]
        wda.set("GET /source") { _ in (200, ["value": root]) }

        let (core, _, _) = makeCore(wda) { $0.approvalWait = 0 }
        _ = await core.call("look", [:])
        let result = await core.call("do", ["actions": [["tap": [192, 764]]]])
        XCTAssertTrue(result.text.contains("approval_required"), result.text)
        let pending = try XCTUnwrap(core.pendingApproval)
        XCTAssertFalse(pending.stopsWhenOff)
        XCTAssertTrue(pending.reason.contains("a payment"), pending.reason)
        XCTAssertTrue(wda.bodies("POST /wda/tap").isEmpty)
    }

    /// Dragging with `hold_ms > 0` to drop onto a textless button with a sensitive deletion
    /// identifier (inside a menu or dialog) must require approval before any drag is sent.
    func testHoldDragDropOntoTextlessDeleteIdentifierRequiresApproval() async throws {
        let wda = FakeWDA()
        wda.set("GET /wda/activeAppInfo") { _ in
            (200, ["value": ["bundleId": "com.example.files", "name": "Files"]])
        }
        let root: JSON = [
            "type": "XCUIElementTypeApplication",
            "label": "Files",
            "rect": ["x": 0, "y": 0, "width": 390, "height": 844],
            "children": [
                [
                    "type": "XCUIElementTypeCell",
                    "label": "Draft.pdf",
                    "rect": ["x": 16, "y": 140, "width": 358, "height": 48],
                    "children": [],
                ],
                [
                    "type": "XCUIElementTypeMenu",
                    "label": "",
                    "rect": ["x": 16, "y": 720, "width": 358, "height": 80],
                    "children": [
                        [
                            "type": "XCUIElementTypeButton",
                            "label": "",
                            "name": "deleteButton",
                            "rect": ["x": 160, "y": 740, "width": 64, "height": 48],
                            "children": [],
                        ],
                    ],
                ],
            ],
        ]
        wda.set("GET /source") { _ in (200, ["value": root]) }

        let (core, _, _) = makeCore(wda) { $0.approvalWait = 0 }
        _ = await core.call("look", [:])
        let result = await core.call("do", ["actions": [["drag": ["from": [100, 164], "to": [192, 764], "hold_ms": 500]]]])
        XCTAssertTrue(result.text.contains("approval_required"), result.text)
        let pending = try XCTUnwrap(core.pendingApproval)
        XCTAssertFalse(pending.stopsWhenOff)
        XCTAssertTrue(pending.reason.contains("deleting"), pending.reason)
        XCTAssertTrue(wda.bodies("POST /wda/pressAndDragWithVelocity").isEmpty)
        XCTAssertTrue(wda.bodies("POST /wda/dragfromtoforduration").isEmpty)
    }

    /// When a visible optional Send button and an overlapping textless payButton share the tapped
    /// coordinates in a messaging app, the approval reason must surface the mandatory payment reason
    /// rather than masking it behind an optional sending reason alone.
    func testOverlappingVisibleSendAndTextlessPayButtonSurfacesPaymentReason() async throws {
        let wda = FakeWDA()
        wda.set("GET /wda/activeAppInfo") { _ in
            (200, ["value": ["bundleId": "com.apple.MobileSMS", "name": "Messages"]])
        }
        let root: JSON = [
            "type": "XCUIElementTypeApplication",
            "label": "Messages",
            "rect": ["x": 0, "y": 0, "width": 390, "height": 844],
            "children": [
                [
                    "type": "XCUIElementTypeButton",
                    "label": "Send",
                    "rect": ["x": 16, "y": 740, "width": 358, "height": 48],
                    "children": [],
                ],
                [
                    "type": "XCUIElementTypeButton",
                    "label": "",
                    "name": "payButton",
                    "rect": ["x": 16, "y": 740, "width": 358, "height": 48],
                    "children": [],
                ],
            ],
        ]
        wda.set("GET /source") { _ in (200, ["value": root]) }

        let (core, _, _) = makeCore(wda) { $0.approvalWait = 0 }
        _ = await core.call("look", [:])
        let result = await core.call("do", ["actions": [["tap": [192, 764]]]])
        XCTAssertTrue(result.text.contains("approval_required"), result.text)
        let pending = try XCTUnwrap(core.pendingApproval)
        XCTAssertFalse(pending.stopsWhenOff)
        XCTAssertTrue(pending.reason.contains("a payment"), pending.reason)
        XCTAssertTrue(pending.reason.contains("sending a message"), pending.reason)
        XCTAssertTrue(wda.bodies("POST /wda/tap").isEmpty)
    }

    /// Compound action identifiers containing page-context or settings nouns alongside explicit
    /// payment or deletion verbs must still require approval in both normal and Never Ask modes,
    /// while pure navigation/settings identifiers paired with benign visible labels stay allowed.
    func testCompoundActionIdentifiersWithBrowseNounsRequireApproval() {
        let rules = SensitivityRules()
        let offRules = rules.asked(.off)
        let shop = Foreground(bundleID: "com.example.shop", name: "Shop")

        let guardedPaymentCases: [(label: String, identifier: String, expectedWord: String)] = [
            ("Confirm", "order_details_pay_now", "pay"),
            ("Confirm", "product_details_buy_now", "buy"),
            ("Confirm", "invoice_detail.pay", "pay"),
            ("Confirm", "payment_method_pay_now", "pay"),
            ("Confirm", "payment_methods_pay_now", "pay"),
            ("Confirm", "payment_method_purchase_button", "payment"),
            ("Confirm", "paymentMethodPurchaseButton", "payment"),
            ("Confirm", "payment_methods_purchase_button", "payment"),
            ("Confirm", "payment_settings_purchase_button", "payment"),
            ("Confirm", "payment_settings_subscribe", "payment"),
            ("Confirm", "subscription_details_subscribe_now", "subscribe"),
            ("Confirm", "confirmPaymentButton", "payment"),
        ]
        for item in guardedPaymentCases {
            let button = Element(type: "Button", label: item.label, value: nil, identifier: item.identifier,
                                 frame: Rect(x: 16, y: 700, width: 358, height: 44), depth: 1, node: 2, end: 2)
            for (modeName, activeRules) in [("confirm", rules), ("off", offRules)] {
                let why = activeRules.reason(touching: button, typing: false, app: shop, secureOnScreen: false, in: [button])
                XCTAssertEqual(why, "a payment (\"\(item.expectedWord)\")", "\(modeName): \(item.label) / \(item.identifier)")
            }
        }

        let menu = Element(type: "Menu", label: nil, value: nil, identifier: nil,
                           frame: Rect(x: 160, y: 200, width: 200, height: 120), depth: 1, node: 2, end: 3)
        let okDelete = Element(type: "MenuItem", label: "OK", value: nil, identifier: "deleteButton",
                               frame: Rect(x: 160, y: 244, width: 200, height: 44), depth: 2, node: 3, end: 3)
        for (modeName, activeRules) in [("confirm", rules), ("off", offRules)] {
            let why = activeRules.reason(touching: okDelete, typing: false, app: shop, secureOnScreen: false, in: [menu, okDelete])
            XCTAssertEqual(why, "deleting (\"delete\")", "\(modeName): OK / deleteButton")
        }

        let deleteMethod = Element(type: "MenuItem", label: "OK", value: nil, identifier: "payment_methods_delete_button",
                                   frame: Rect(x: 160, y: 244, width: 200, height: 44), depth: 2, node: 3, end: 3)
        for (modeName, activeRules) in [("confirm", rules), ("off", offRules)] {
            let why = activeRules.reason(touching: deleteMethod, typing: false, app: shop, secureOnScreen: false, in: [menu, deleteMethod])
            XCTAssertNotNil(why, "\(modeName): OK / payment_methods_delete_button")
        }

        for (type, visibleLabel, identifier) in [
            ("Button", "History", "paymentHistoryButton"),
            ("Button", "Settings", "paymentSettings"),
            ("Button", "History", "purchaseHistory"),
            ("Button", "Methods", "payment_methods_row"),
            ("Cell", "Methods", "payment_methods_row"),
        ] {
            let control = Element(type: type, label: visibleLabel, value: nil, identifier: identifier,
                                  frame: Rect(x: 16, y: 200, width: 200, height: 44), depth: 1, node: 2, end: 2)
            XCTAssertNil(rules.reason(touching: control, typing: false, app: shop, secureOnScreen: false, in: [control]), "\(type) \(visibleLabel) / \(identifier)")
        }
    }

    /// End-to-end core check: tapping a generic "Confirm" button whose accessibility identifier
    /// combines a detail-screen prefix with a payment verb must block in both normal and Never Ask
    /// modes without sending a tap, while pure navigation entries remain tappable without prompts.
    func testCoreTapOnDetailScreenPaymentIdentifiersBlocksInConfirmAndNeverAsk() async throws {
        for mode in [ApprovalMode.confirm, ApprovalMode.off] {
            for identifier in [
                "order_details_pay_now",
                "product_details_buy_now",
                "invoice_detail.pay",
                "payment_method_purchase_button",
                "paymentMethodPurchaseButton",
                "payment_methods_purchase_button",
                "payment_settings_purchase_button",
            ] {
                let wda = FakeWDA()
                wda.set("GET /wda/activeAppInfo") { _ in
                    (200, ["value": ["bundleId": "com.example.shop", "name": "Shop"]])
                }
                let root: JSON = [
                    "type": "XCUIElementTypeApplication",
                    "label": "Shop",
                    "rect": ["x": 0, "y": 0, "width": 390, "height": 844],
                    "children": [
                        [
                            "type": "XCUIElementTypeButton",
                            "label": "Confirm",
                            "name": .string(identifier),
                            "rect": ["x": 16, "y": 740, "width": 358, "height": 48],
                            "children": [],
                        ],
                    ],
                ]
                wda.set("GET /source") { _ in (200, ["value": root]) }

                let (core, _, _) = makeCore(wda) {
                    $0.approvalWait = 0
                    $0.approvalMode = { mode }
                }
                _ = await core.call("look", [:])
                let result = await core.call("do", ["actions": [["tap": 1]]])
                XCTAssertTrue(result.text.contains("approval_required"), "\(mode) \(identifier): \(result.text)")
                let pending = try XCTUnwrap(core.pendingApproval, "\(mode) \(identifier)")
                XCTAssertFalse(pending.stopsWhenOff, "\(mode) \(identifier)")
                XCTAssertTrue(pending.reason.contains("a payment"), "\(mode) \(identifier): \(pending.reason)")
                XCTAssertTrue(wda.bodies("POST /wda/tap").isEmpty, "\(mode) \(identifier)")
            }
        }

        for (label, identifier) in [("History", "paymentHistoryButton"), ("Methods", "payment_methods_row")] {
            let wda = FakeWDA()
            wda.set("GET /wda/activeAppInfo") { _ in
                (200, ["value": ["bundleId": "com.example.shop", "name": "Shop"]])
            }
            let root: JSON = [
                "type": "XCUIElementTypeApplication",
                "label": "Shop",
                "rect": ["x": 0, "y": 0, "width": 390, "height": 844],
                "children": [
                    [
                        "type": "XCUIElementTypeButton",
                        "label": .string(label),
                        "name": .string(identifier),
                        "rect": ["x": 16, "y": 200, "width": 200, "height": 44],
                        "children": [],
                    ],
                ],
            ]
            wda.set("GET /source") { _ in (200, ["value": root]) }

            let (core, _, _) = makeCore(wda) { $0.approvalWait = 0 }
            _ = await core.call("look", [:])
            let result = await core.call("do", ["actions": [["tap": 1]]])
            XCTAssertFalse(result.text.contains("approval_required"), "\(label) / \(identifier): \(result.text)")
            XCTAssertNil(core.pendingApproval, "\(label) / \(identifier)")
            XCTAssertEqual(wda.bodies("POST /wda/tap").count, 1, "\(label) / \(identifier)")
        }
    }
}
