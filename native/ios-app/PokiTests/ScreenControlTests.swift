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
        XCTAssertTrue(noted.contains("Headless Mode on"))
        XCTAssertTrue(noted.contains("ishbots__ask_bot"))
        XCTAssertTrue(ScreenControl.refusal.hasPrefix("not_sent: Ishoki is headless"))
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

    func testABotsHeadlessTaskTurnsTheScreenOffOnlyWhileItRuns() {
        ScreenControl.set(true)
        XCTAssertTrue(ScreenControl.allowed)
        ScreenControl.beginHeadlessTask()
        XCTAssertFalse(ScreenControl.allowed, "no screen while a bot's task runs headless")
        XCTAssertTrue(ScreenControl.ownerAllowed, "the owner's own switch is untouched")
        XCTAssertFalse(ScreenControl.keeps("look"))
        XCTAssertTrue(ScreenControl.keeps("ishbots__ask_bot"))
        let noted = ScreenControl.noted("Find it.")
        XCTAssertTrue(noted.contains("Headless for Ish Bots"))
        XCTAssertTrue(noted.contains("do not ask them anything"))
        ScreenControl.beginHeadlessTask()
        ScreenControl.endHeadlessTask()
        XCTAssertFalse(ScreenControl.allowed, "a second bot task still runs")
        ScreenControl.endHeadlessTask()
        ScreenControl.endHeadlessTask()
        XCTAssertTrue(ScreenControl.allowed, "never below zero")
        XCTAssertEqual(ScreenControl.noted("Find it."), "Find it.")
    }

    func testOnlyTheConnectorsBotTasksAreBotTasksAndKeepTheirNoteInHeadlessMode() {
        XCTAssertTrue(ScreenControl.isBotTask("Task from the Ish Bots bot \"Sage\" (through the ishoki connector):\nFind my next meeting."))
        XCTAssertTrue(ScreenControl.isBotTask("  Task from the Ish Bots bot \"X\": go"))
        XCTAssertFalse(ScreenControl.isBotTask("Find my next meeting."), "the owner's own task from the page")
        XCTAssertFalse(ScreenControl.isBotTask("Please: Task from the Ish Bots bot"))
        ScreenControl.set(false)
        ScreenControl.beginHeadlessTask()
        defer { ScreenControl.endHeadlessTask() }
        let noted = ScreenControl.noted("Find it.")
        XCTAssertTrue(noted.contains("Headless Mode on"))
        XCTAssertTrue(noted.contains("do not ask them anything"), "a bot's task keeps its own note")
    }

    func testHeadlessForIshBotsIsOnUnlessTurnedOff() {
        let defaults = UserDefaults.standard
        let kept = defaults.object(forKey: ScreenControl.botsKey)
        defer { if let kept { defaults.set(kept, forKey: ScreenControl.botsKey) } else { defaults.removeObject(forKey: ScreenControl.botsKey) } }
        defaults.removeObject(forKey: ScreenControl.botsKey)
        XCTAssertTrue(ScreenControl.botsHeadless)
        ScreenControl.setBotsHeadless(false)
        XCTAssertFalse(ScreenControl.botsHeadless)
    }

    func testAPhoneStepIsRefusedBeforeTheSessionStartsWhenOff() async {
        ScreenControl.set(false)
        let model = AppModel(launcher: FakeLauncher(), pairer: FakePairing(), imageMounted: { true }, computerPrepared: true)
        defer { model.stopSession() }
        for name in ["look", "do", "open_app"] {
            let answer = await model.runTool(name, arguments: name == "do" ? #"{"actions":[]}"# : "{}")
            XCTAssertTrue(answer.isError, name)
            XCTAssertTrue(answer.text.hasPrefix("not_sent: Ishoki is headless"), "\(name): \(answer.text)")
            XCTAssertNil(answer.jpeg)
        }
        XCTAssertFalse(model.sessionOn, "Screen Control off never starts automation")
        XCTAssertFalse(model.sessionStarting)
    }
}
