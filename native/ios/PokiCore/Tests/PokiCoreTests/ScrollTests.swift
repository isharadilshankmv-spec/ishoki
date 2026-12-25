import XCTest
@testable import PokiCore

final class ScrollTests: XCTestCase {
    private func listTree(shift: Double = 0, appLabel: String = "List") -> [Node] {
        [
            Node("NavigationBar", "Feed", [0, 44, 390, 44], [
                Node("Button", "Back", [12, 50, 44, 32]),
                Node("StaticText", appLabel, [140, 52, 110, 28]),
            ]),
            Node("Table", nil, [0, 100, 390, 744], (0..<40).map { index in
                Node("Cell", "Row \(index)", [16, Double(100 + index * 44) - shift, 358, 44])
            }),
        ]
    }

    func testScrollToStopsWhenForegroundAppChangesWithSameTreeStructure() async {
        let (core, wda, _) = makeCore()
        let activeApp = LockedBox<(bundleID: String, name: String)>(("com.example.alpha", "Alpha"))
        let shift = LockedBox(0.0)
        wda.set("GET /wda/activeAppInfo") { _ in
            let current = activeApp.value
            return (200, ["value": ["bundleId": .string(current.bundleID), "name": .string(current.name)]])
        }
        wda.tree(listTree(shift: 0, appLabel: "Feed"), app: "Alpha")
        let drags = LockedBox(0)
        wda.set("POST /wda/pressAndDragWithVelocity") { _ in
            drags.update { $0 += 1 }
            shift.update { $0 += 220 }
            activeApp.value = ("com.example.beta", "Beta")
            // Keep an identical tree structure and overlapping chrome so only the foreground app check catches the switch.
            wda.tree(self.listTree(shift: shift.value, appLabel: "Feed"), app: "Beta")
            return (200, ["value": .null])
        }

        _ = await core.call("look", [:])
        let result = await core.call("do", ["actions": [["scroll_to": ["text": "Row 99", "max_swipes": 5]]]])

        XCTAssertEqual(drags.value, 1, "scroll_to must stop immediately after a swipe switches the foreground app: \(result.text)")
        XCTAssertTrue(
            result.text.contains("1 swipes, \"Row 99\" not found: the last swipe changed the screen (Beta is in front now): the list is gone, so the scroll stopped"),
            result.text
        )
    }

    func testScrollToPreservesForegroundBaselineWhenReadOmitsBundleID() async {
        let (core, wda, _) = makeCore()
        let activeApp = LockedBox<(bundleID: String?, name: String?)>(("com.example.alpha", "Alpha"))
        let shift = LockedBox(0.0)
        let drags = LockedBox(0)
        wda.set("GET /wda/activeAppInfo") { _ in
            let current = activeApp.value
            var value: [String: JSON] = [:]
            if let bundleID = current.bundleID { value["bundleId"] = .string(bundleID) }
            if let name = current.name { value["name"] = .string(name) }
            return (200, ["value": .object(value)])
        }
        wda.tree(listTree(shift: 0, appLabel: "Feed"), app: "Alpha")
        wda.set("POST /wda/pressAndDragWithVelocity") { _ in
            let count = drags.update { $0 += 1; return $0 }
            shift.update { $0 += 220 }
            if count == 1 {
                // Simulate a transient tree read with an empty bundle ID; the baseline must remain com.example.alpha.
                activeApp.value = ("", nil)
                wda.tree(self.listTree(shift: shift.value, appLabel: "Feed"), app: "Alpha")
            } else {
                activeApp.value = ("com.example.beta", "Beta")
                wda.tree(self.listTree(shift: shift.value, appLabel: "Feed"), app: "Beta")
            }
            return (200, ["value": .null])
        }

        _ = await core.call("look", [:])
        let result = await core.call("do", ["actions": [["scroll_to": ["text": "Row 99", "max_swipes": 5]]]])

        XCTAssertEqual(drags.value, 2, "scroll_to should ignore an empty bundle ID read and still catch the later switch to Beta: \(result.text)")
        XCTAssertTrue(
            result.text.contains("2 swipes, \"Row 99\" not found: the last swipe changed the screen (Beta is in front now): the list is gone, so the scroll stopped"),
            result.text
        )
    }

    func testScrollToContinuesWithinSameForegroundApp() async {
        let (core, wda, _) = makeCore()
        let shift = LockedBox(0.0)
        wda.set("GET /wda/activeAppInfo") { _ in
            (200, ["value": ["bundleId": "com.example.alpha", "name": "Alpha"]])
        }
        wda.tree(listTree(shift: 0, appLabel: "Feed"), app: "Alpha")
        wda.set("POST /wda/pressAndDragWithVelocity") { _ in
            shift.update { $0 += 350 }
            wda.tree(self.listTree(shift: shift.value, appLabel: "Feed"), app: "Alpha")
            return (200, ["value": .null])
        }

        _ = await core.call("look", [:])
        let result = await core.call("do", ["actions": [["scroll_to": ["text": "Row 25", "max_swipes": 6]]]])

        XCTAssertTrue(result.text.contains("found at"), result.text)
        XCTAssertFalse(result.text.contains("changed the screen"), result.text)
    }
}
