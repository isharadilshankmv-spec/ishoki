import Foundation
import PokiCore
import XCTest
@testable import Poki

/// Screen Control (Settings › Screen Control; the owner, Dec 24 2026: "make sure there is an option to
/// turn the screen control off but it still goes and get things done"). Off: the model is not offered
/// the screen tools, is told how to work without them, and a phone step is refused before the
/// automation session starts.
@MainActor
final class ScreenControlTests: XCTestCase {
    private var saved: Any?

    override func setUp() {
        super.setUp()
        saved = UserDefaults.standard.object(forKey: ScreenControl.key)
    }

    override func tearDown() {
        if let saved { UserDefaults.standard.set(saved, forKey: ScreenControl.key) } else { UserDefaults.standard.removeObject(forKey: ScreenControl.key) }
        super.tearDown()
    }

    func testOnByDefaultKeepsEveryToolAndTheInstructions() {
        UserDefaults.standard.removeObject(forKey: ScreenControl.key)
        XCTAssertTrue(ScreenControl.allowed)
        for name in ["look", "do", "open_app", "get_screenshot"] { XCTAssertTrue(ScreenControl.keeps(name), name) }
        XCTAssertEqual(ScreenControl.noted("Do the task."), "Do the task.")
    }

    func testOffWithholdsOnlyTheScreenToolsAndTellsTheModel() {
        ScreenControl.set(false)
        XCTAssertFalse(ScreenControl.allowed)
        for name in ["look", "do", "open_app", "get_screenshot", "find_app", "count_messages", "wait_for_counted_scroll_reply"] {
            XCTAssertFalse(ScreenControl.keeps(name), name)
        }
        for name in ["status", "skills", "finish_task", "report_plan", "ask_user", "ishbots__ask_bot", "personal_context"] {
            XCTAssertTrue(ScreenControl.keeps(name), name)
        }
        let noted = ScreenControl.noted("Do the task.")
        XCTAssertTrue(noted.hasPrefix("Do the task."))
        XCTAssertTrue(noted.contains("Screen Control is off"))
        XCTAssertTrue(noted.contains("ishbots__ask_bot"))
        XCTAssertTrue(ScreenControl.refusal.hasPrefix("not_sent: Screen Control is off"))
    }

    func testOffLeavesNoScreenToolInTheChatsDeclaration() {
        ScreenControl.set(false)
        let declared = Harness.toolSpecs(inSplitView: false, includeScreenHistory: false).filter { ScreenControl.keeps($0.name) }.map(\.name)
        XCTAssertFalse(declared.contains("look"))
        XCTAssertFalse(declared.contains("do"))
        XCTAssertTrue(declared.contains(where: { !ScreenControl.screenTools.contains($0) }), "the web and task tools stay: \(declared)")
        ScreenControl.set(true)
        let all = Harness.toolSpecs(inSplitView: false, includeScreenHistory: false).filter { ScreenControl.keeps($0.name) }.map(\.name)
        XCTAssertTrue(all.contains("look"))
        XCTAssertTrue(all.contains("do"))
    }

    func testAPhoneStepIsRefusedBeforeTheSessionStartsWhenOff() async {
        ScreenControl.set(false)
        let model = AppModel(launcher: FakeLauncher(), pairer: FakePairing(), imageMounted: { true }, computerPrepared: true)
        defer { model.stopSession() }
        for name in ["look", "do", "open_app"] {
            let answer = await model.runTool(name, arguments: name == "do" ? #"{"actions":[]}"# : "{}")
            XCTAssertTrue(answer.isError, name)
            XCTAssertTrue(answer.text.hasPrefix("not_sent: Screen Control is off"), "\(name): \(answer.text)")
            XCTAssertNil(answer.jpeg)
        }
        XCTAssertFalse(model.sessionOn, "Screen Control off never starts automation")
        XCTAssertFalse(model.sessionStarting)
    }
}
