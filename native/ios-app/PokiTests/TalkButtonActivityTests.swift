import ActivityKit
import AppIntents
import SwiftUI
import XCTest
@testable import Poki

/// Ishoki's Live Activity carries Talk while it stands by and when a run has just finished (the owner,
/// Dec 26 2026: "when it's running can we please also have an option for me to turn it on"): the card
/// stays in the Dynamic Island and on the Lock Screen, and its button starts a talk where you are,
/// without opening Ishoki.
@MainActor
final class TalkButtonActivityTests: XCTestCase {
    private func state(_ phase: PokiState.Phase, _ headline: String) -> PokiState {
        PokiState(phase: phase, headline: headline, thumbnailVersion: 0)
    }

    func testStandingByTheCardAndTheIslandCarryTalk() {
        for headline in ["Waiting for agent", "Ready for the agent", "Runner asleep"] {
            let face = state(.idle, headline).face
            XCTAssertTrue(face.startsTalk, headline)
            XCTAssertFalse(face.endsTalk, headline)
            XCTAssertTrue(face.hasTalkButton, headline)
            XCTAssertEqual(face.content, StatusWord.ready.text, headline)
            XCTAssertEqual(face.subtitle, String(activity: "Tap Talk and say what you want."), headline)
            XCTAssertEqual(face.size, ActivityFace.Size.working, "as tall as during a talk, so the button has its room: \(headline)")
            XCTAssertEqual(face.bottom, ActivityFace.Bottom.none, headline)
            XCTAssertFalse(face.shieldsTaps, "a tap beside the button still opens Ishoki: \(headline)")
            XCTAssertFalse(face.talkGlow, headline)
            // The island and the card are as tall as a talk's, which carries End in the same place.
            var talking = state(.idle, "Listening")
            talking.voice = .listening
            XCTAssertEqual(ActivityMetrics.sizes(face).island, ActivityMetrics.sizes(talking.face).island, headline)
            XCTAssertEqual(ActivityMetrics.sizes(face).lock, ActivityMetrics.sizes(talking.face).lock, headline)
        }
    }

    func testATalkCarriesEndAndNotTalk() {
        for voice in [PokiState.Voice.connecting, .listening, .thinking, .working, .typing, .speaking, .finishingOpening] {
            var talking = state(.idle, "Listening")
            talking.voice = voice
            XCTAssertTrue(talking.face.endsTalk, voice.rawValue)
            XCTAssertFalse(talking.face.startsTalk, voice.rawValue)
        }
    }

    /// The samples of the Live Activity (Debug › Live Activity) that carry Talk: Ishoki standing by, and
    /// a run that has just finished with no talk on.
    private static let talkSamples: Set<String> = ["ready", "idle", "done", "plandone", "donejust", "donelong", "doneresult", "donetask"]

    /// Talk is on the card only while Ishoki stands by or a run has just finished: never over a run, an
    /// approval, a hand-off, a question, a problem, the setup, or while Ishoki is still on its way up.
    func testOnlyStandingByAndAFinishedRunCarryTalk() {
        let samples = ActivityPreview.makeSamples()
        XCTAssertTrue(Self.talkSamples.isSubset(of: Set(samples.map(\.0))), "the samples this test names must exist")
        for (name, sample) in samples {
            XCTAssertEqual(sample.face.startsTalk, Self.talkSamples.contains(name), name)
        }
        for headline in ["Connecting", "Checking pairing", "Opening tunnel", "Preparing", "Starting", "Needs loopback", "Paired"] {
            let face = state(.idle, headline).face
            XCTAssertFalse(face.startsTalk, headline)
            XCTAssertEqual(face.size, ActivityFace.Size.low, headline)
        }
        for phase in [PokiState.Phase.working, .approval, .deciding, .pairing, .setup, .problem, .stopped, .handoff, .question] {
            XCTAssertFalse(state(phase, "Waiting for agent").face.startsTalk, phase.rawValue)
        }
        // What the card shows may be old (iOS says the content is past its date): no button on it.
        XCTAssertFalse(state(.idle, "Waiting for agent").face(stale: true).startsTalk)
        XCTAssertFalse(state(.done, "Finished").face(stale: true).startsTalk)
    }

    /// The island opens by itself when a run finishes: Talk is on it for the next request, under what
    /// the run came to. A talk that is on keeps the card as it was, and so does a run the owner stopped
    /// (on the card Talk would stand where Stop was pressed a moment before).
    func testAFinishedRunCarriesTalkAndAStoppedOneDoesNot() {
        var done = state(.done, "Finished")
        done.result = "Sent Mom \u{201C}On my way\u{201D}"
        done.since = Date(timeIntervalSince1970: 1_800_000_000)
        done.endedAt = done.since?.addingTimeInterval(84)
        let face = done.face
        XCTAssertTrue(face.startsTalk)
        XCTAssertEqual(face.size, ActivityFace.Size.working)
        XCTAssertEqual(face.kicker, StatusWord.done.text)
        XCTAssertEqual(face.content, "Sent Mom \u{201C}On my way\u{201D}", "the run's own words stay")
        XCTAssertEqual(face.subtitle, done.runTime)
        XCTAssertEqual(face.compact, ActivityFace.Compact.symbol("checkmark", .accent), "the folded island still says it is done")
        // Under Done and the run's two lines the card is the taller one, so Talk keeps its room.
        XCTAssertEqual(ActivityMetrics.sizes(face).lock, 134)
        XCTAssertEqual(ActivityMetrics.sizes(face).island, 154)

        var talking = done
        talking.voice = .listening
        XCTAssertFalse(talking.face.startsTalk, "a talk is on already")
        XCTAssertEqual(talking.face.size, ActivityFace.Size.low)

        let stopped = state(.stopped, "Stopped").face
        XCTAssertFalse(stopped.startsTalk)
        XCTAssertEqual(stopped.size, ActivityFace.Size.low)
    }

    /// The button's intent starts the talk in the app (LiveActivityIntent), from the background
    /// (AudioRecordingIntent), without bringing Ishoki to the front.
    func testTalkRunsInTheAppWithoutOpeningIt() {
        XCTAssertFalse(TurnOnIshokiIntent.openAppWhenRun)
        XCTAssertTrue(TurnOnIshokiIntent.isDiscoverable, "Siri's \u{201C}turn on Ishoki\u{201D} is the same intent")
        let intent: any AppIntent = TurnOnIshokiIntent()
        XCTAssertTrue(intent is any LiveActivityIntent)
        XCTAssertTrue(intent is any AudioRecordingIntent)
    }

    func testTheSwitchIsOnUnlessTurnedOffAndUnitTestsRunWithoutIt() {
        XCTAssertEqual(ActivityController.keepsTalkReadyUnderTest, false, "unit tests keep the idle Live Activity away")
        XCTAssertFalse(ActivityController.keepsTalkReady)
        XCTAssertTrue(ActivityController().hidesWhenIdle())

        let key = ActivityController.keepsTalkReadyKey
        let saved = UserDefaults.standard.object(forKey: key)
        ActivityController.keepsTalkReadyUnderTest = nil
        defer {
            ActivityController.keepsTalkReadyUnderTest = false
            if let saved { UserDefaults.standard.set(saved, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        UserDefaults.standard.removeObject(forKey: key)
        XCTAssertTrue(ActivityController.keepsTalkReady, "on unless the owner turned it off")
        XCTAssertFalse(ActivityController().hidesWhenIdle())
        UserDefaults.standard.set(false, forKey: key)
        XCTAssertFalse(ActivityController.keepsTalkReady)
        XCTAssertTrue(ActivityController().hidesWhenIdle())
        UserDefaults.standard.set(true, forKey: key)
        XCTAssertTrue(ActivityController.keepsTalkReady)
    }

    /// Settings › Voice Interaction › Talk Button writes the switch and tells the Live Activity.
    func testTheSettingsSwitchIsKeptAndRead() throws {
        let key = ActivityController.keepsTalkReadyKey
        let saved = UserDefaults.standard.object(forKey: key)
        ActivityController.keepsTalkReadyUnderTest = nil
        defer {
            ActivityController.keepsTalkReadyUnderTest = false
            if let saved { UserDefaults.standard.set(saved, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        let isolated = try IsolatedTestStorage()
        defer { try? isolated.tearDown() }
        let model = AppModel(storage: isolated.storage, computerPrepared: true)
        model.setShowsTalkReady(false)
        XCTAssertFalse(model.showsTalkReady)
        XCTAssertEqual(UserDefaults.standard.object(forKey: key) as? Bool, false)
        XCTAssertTrue(ActivityController().hidesWhenIdle())
        model.setShowsTalkReady(true)
        XCTAssertTrue(model.showsTalkReady)
        XCTAssertEqual(UserDefaults.standard.object(forKey: key) as? Bool, true)
        XCTAssertFalse(ActivityController().hidesWhenIdle())
    }

    /// With the switch on the Live Activity stays while Ishoki stands by; turned off in Settings it goes
    /// at once and waits for the next work, and turned on again it comes back.
    func testStandingByKeepsTheLiveActivityWhileTheSwitchIsOn() async throws {
        let activity = ActivityController()
        activity.hidesWhenIdle = { false }
        activity.start(deviceName: "Talk Button")
        try XCTSkipUnless(activity.isRunning, "ActivityKit did not start a Live Activity here: \(activity.lastError ?? "no reason given")")
        XCTAssertFalse(activity.waitsForWork)
        XCTAssertTrue(activity.state.face.startsTalk)

        activity.hidesWhenIdle = { true }
        activity.idleSettingChanged()
        XCTAssertFalse(activity.isRunning, "turned off: nothing stays while Ishoki waits")
        XCTAssertTrue(activity.waitsForWork)

        activity.hidesWhenIdle = { false }
        activity.idleSettingChanged()
        XCTAssertTrue(activity.isRunning, activity.lastError ?? "turned on again: the card comes back")
        await activity.end(dismissalPolicy: .immediate)?.value
    }

    /// On the Lock Screen card Talk is whole (a capsule 34 points high) and stands inside the card, clear
    /// of its lower edge, standing by and under a finished run's lines.
    func testTheLockScreenCardKeepsTalkWholeAndInsideTheCard() throws {
        let previous = AppLocalization.shared.preference
        defer { AppLocalization.shared.preference = previous }
        let savedPicture = Thumbnail.previewImage
        Thumbnail.previewImage = nil
        defer { Thumbnail.previewImage = savedPicture }
        let width = 371
        let space = CGColorSpaceCreateDeviceRGB()
        for locale in ["en", "zh-Hans"] {
            AppLocalization.shared.preference = locale
            let finished = ActivityPreview.makeSamples().filter { Self.talkSamples.contains($0.0) && $0.1.phase == .done }
            for (label, sample) in [("ready", state(.idle, "Waiting for agent"))] + finished {
                let face = sample.face
                let sizes = ActivityMetrics.sizes(face)
                let height = Int(sizes.lock)
                let view = LockScreenCard(face: face)
                    .dynamicTypeSize(...ActivityMetrics.largestType)
                    .frame(width: CGFloat(width), height: CGFloat(height))
                let renderer = ImageRenderer(content: view)
                renderer.scale = 1
                let cgImage = try XCTUnwrap(renderer.cgImage, "\(locale) \(label)")
                var pixels = [UInt8](repeating: 0, count: width * height * 4)
                let context = try XCTUnwrap(CGContext(
                    data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ))
                context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
                // The capsule's rows: the rows with a long white run in the words' column. The words are
                // white too, but no row of text has 40 white points side by side; neither have the
                // capsule's own rows through its word and mark, so its top and bottom bands are found
                // and its height is taken from the first of them to the last.
                var rows: [Int] = []
                for y in 0..<height {
                    var run = 0, longest = 0
                    for x in Int(sizes.lockLeft)..<(width - 70) {
                        let at = (y * width + x) * 4
                        if pixels[at] > 240, pixels[at + 1] > 240, pixels[at + 2] > 240, pixels[at + 3] > 240 { run += 1; longest = max(longest, run) } else { run = 0 }
                    }
                    if longest >= 40 { rows.append(y) }
                }
                let top = try XCTUnwrap(rows.first, "\(locale) \(label): no Talk capsule on the card")
                let bottom = try XCTUnwrap(rows.last)
                XCTAssertGreaterThanOrEqual(bottom - top + 1, 30, "\(locale) \(label): the capsule is whole (\(top)...\(bottom))")
                XCTAssertLessThanOrEqual(bottom - top + 1, Int(ActivityMetrics.stopCapsule) + 2, "\(locale) \(label): nothing else white stands with the capsule (\(top)...\(bottom))")
                XCTAssertLessThanOrEqual(bottom, height - 9, "\(locale) \(label): the capsule keeps clear of the card's lower edge (\(bottom) of \(height))")
                XCTAssertGreaterThanOrEqual(top, 60, "\(locale) \(label): the capsule stands under the words (\(top))")
            }
        }
    }

    /// On the expanded Dynamic Island the words and Talk stay above the 12.33-point strip iOS cuts off
    /// the bottom, as a talk's End does (ESP-981's check, for the card that carries Talk).
    func testTheExpandedIslandKeepsTalkInsideTheSystemClip() throws {
        let previous = AppLocalization.shared.preference
        defer { AppLocalization.shared.preference = previous }
        let width = 374
        let clip = Int(ActivityMetrics.islandClip)
        let space = CGColorSpaceCreateDeviceRGB()
        for locale in ["en", "zh-Hans"] {
            AppLocalization.shared.preference = locale
            var withEvent = state(.idle, "Waiting for agent")
            withEvent.event = .init(kind: .finished, text: "Run finished")
            let finished = ActivityPreview.makeSamples().filter { Self.talkSamples.contains($0.0) && $0.1.phase == .done }
            XCTAssertEqual(finished.count, 6, "\(locale)")
            for (label, sample) in [("ready", state(.idle, "Waiting for agent")), ("ready+event", withEvent)] + finished {
                let face = sample.face
                XCTAssertTrue(face.startsTalk, "\(locale) \(label)")
                let sizes = ActivityMetrics.sizes(face)
                let height = Int(sizes.island - ActivityMetrics.cameraRow)
                let split = Int(sizes.islandLeft)
                let view = IslandBottom(face: face)
                    .dynamicTypeSize(...ActivityMetrics.largestType)
                    .environment(\.isLuminanceReduced, true)
                    .frame(width: CGFloat(width), height: CGFloat(height))
                let renderer = ImageRenderer(content: view)
                renderer.scale = 1
                let cgImage = try XCTUnwrap(renderer.cgImage, "\(locale) \(label)")
                var pixels = [UInt8](repeating: 0, count: width * height * 4)
                let context = try XCTUnwrap(CGContext(
                    data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ))
                context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
                var wordsVisible = 0, wordsClipped = 0, buttonWhite = 0
                for y in 0..<height {
                    let inBottomClip = y >= height - clip
                    for x in split..<width {
                        let at = (y * width + x) * 4
                        guard pixels[at + 3] > 16 else { continue }
                        if inBottomClip { wordsClipped += 1 } else { wordsVisible += 1 }
                        // The button is the one white block on the island: a capsule 34 points high.
                        if pixels[at] > 240, pixels[at + 1] > 240, pixels[at + 2] > 240, pixels[at + 3] > 240 { buttonWhite += 1 }
                    }
                }
                XCTAssertGreaterThan(wordsVisible, 0, "\(locale) \(label): the words and Talk must be drawn")
                XCTAssertEqual(wordsClipped, 0, "\(locale) \(label): the words or Talk reach into the bottom \(clip) pt iOS cuts off")
                XCTAssertGreaterThan(buttonWhite, 34 * 40, "\(locale) \(label): the white Talk capsule must be on the island")
            }
        }
    }
}
