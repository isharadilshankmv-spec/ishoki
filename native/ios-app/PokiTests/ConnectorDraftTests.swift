import SwiftUI
import UIKit
import XCTest
@testable import Poki

@MainActor
final class ConnectorDraftTests: XCTestCase {
    func testSavingTheSameDraftAgainReplacesItsDescriptor() async throws {
        let suite = "connector-draft-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MCPConnectors(defaults: defaults)
        let flow = CustomConnectorDraft()
        var draft = flow.connector(name: "Test Service", url: "https://example.invalid/mcp", sign: .oauth)
        store.addCustom(draft)
        let firstID = draft.id
        draft = flow.connector(name: draft.name, url: draft.url, sign: draft.sign)
        draft.clientID = "corrected-client"
        store.addCustom(draft)

        XCTAssertEqual(draft.id, firstID, "Retrying the creation flow keeps its connector identity")
        XCTAssertEqual(store.custom.count, 1, "Retrying one draft must not add another connector")
        XCTAssertEqual(store.custom.first?.clientID, "corrected-client")
        let reopened = MCPConnectors(defaults: defaults)
        XCTAssertEqual(reopened.custom, [draft], "The replacement must survive reopening the store")
        try await attachScreenshots(store)
    }

    func testSeparateDraftsCanUseTheSameServer() throws {
        let suite = "connector-draft-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MCPConnectors(defaults: defaults)
        let first = CustomConnectorDraft().connector(name: "Test Service", url: "https://example.invalid/mcp", sign: .oauth)
        let second = CustomConnectorDraft().connector(name: first.name, url: first.url, sign: first.sign)
        store.addCustom(first)
        store.addCustom(second)

        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(Set(store.custom.map(\.id)), [first.id, second.id])
    }

    private func attachScreenshots(_ store: MCPConnectors) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        for (style, name) in [(UIUserInterfaceStyle.light, "light"), (.dark, "dark")] {
            let window = UIWindow(windowScene: scene)
            window.frame = previous?.frame ?? scene.screen.bounds
            let controller = UIHostingController(rootView: NavigationStack { ConnectorsView(store: store) })
            window.rootViewController = controller
            window.overrideUserInterfaceStyle = style
            window.makeKeyAndVisible()
            defer { window.isHidden = true; previous?.makeKey() }
            try await Task.sleep(for: .milliseconds(250))
            controller.view.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: controller.view.bounds).image { _ in
                controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = "connector-draft-" + name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}
