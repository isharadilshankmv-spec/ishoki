import XCTest

final class SensesHomeClearUITests: XCTestCase {
    func testFreshHomeSuggestionSurvivesLateOldResult() {
        let app = XCUIApplication()
        app.launchArguments = ["-pokiScreen", "chat", "-pokiUITestSensesHome",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let wifiOnly = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["仅限无线局域网"]
        if wifiOnly.waitForExistence(timeout: 3) { wifiOnly.tap() }
        app.buttons["chat.threads"].tap()
        let details = app.buttons["threads.settings"]
        XCTAssertTrue(details.waitForExistence(timeout: 20))
        details.tap()
        let history = app.buttons["security.screenHistory"]
        if !history.isHittable { app.swipeUp() }
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        history.tap()
        let clear = app.buttons["screenHistory.clear"]
        for _ in 0..<8 where !clear.isHittable { app.swipeUp() }
        XCTAssertTrue(clear.isEnabled)
        clear.tap()
        app.buttons["Everything"].tap()
        // The fixture replaces authentication only; the real confirmation and deletion action run.
        let cleared = app.staticTexts["Reads Kept"]
        XCTAssertTrue(cleared.waitForExistence(timeout: 5))
        XCTAssertFalse(clear.isEnabled, "The normal action must finish deleting the seeded history")
        app.buttons["BackButton"].tap()
        app.buttons["details.done"].tap()
        app.buttons["threads.newChat"].tap()
        let matches = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Fresh suggestion"))
        XCTAssertTrue(matches.firstMatch.waitForExistence(timeout: 10))
        func visible() -> Bool {
            // Marquee repeats pills; its first accessibility match may be the offscreen copy.
            matches.allElementsBoundByIndex.contains { item in
                let seen = item.frame.intersection(app.frame.insetBy(dx: 16, dy: 100))
                return seen.width > 120 && seen.height > 30
            }
        }
        XCTAssertTrue(visible(), "The fresh suggestion must actually be visible on Home")
        app.buttons["fixture.history.release"].tap()
        XCTAssertTrue(app.buttons["Old result released"].waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(visible(), "The late old result must leave the fresh suggestion visible")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Old suggestion")).firstMatch.exists)
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "Fresh Home suggestion survives the old result"
        image.lifetime = .keepAlways
        add(image)
    }
}
