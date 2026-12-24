import Foundation
import os
import PokiCore

enum ComputerPreparation {
    static let enabled = true
}

/// Screen Control, the owner's switch (Settings › Screen Control; the owner, Dec 24 2026: "make sure
/// there is an option to turn the screen control off but it still goes and get things done", "just go
/// through headlessly behind the screen"). Off: no step reads or touches the iPhone's screen, from the
/// chat, voice, Web Control or an outside agent (PokiCore refuses look and do too), and the iPhone is
/// never unlocked for a task. iOS lets an app work other apps only through their screen, so the chat
/// then gets things done without it: Ishoki's own browser (the web tools), the connectors (the Ish Bots
/// connector hands a task to one of the owner's bots, which works on its own computer and accounts),
/// memory and Screen History.
///
/// Settings shows it as Headless Mode, its opposite (the owner, Dec 24 2026: "I still don't see the
/// headless turn on off button"). Headless for Ish Bots (the owner: "turn on headless only for Ish Bots
/// ... they ask, it goes and finds it without even letting me know and delivers") makes a bot's task
/// headless while it runs: a task the ishoki connector sends for one of his bots, which starts with
/// botTaskMarker. The owner's own task on the Web Control page may use the screen as before. Only that
/// task is headless: the owner's own voice keeps the screen (ownerAllowed) meanwhile.
enum ScreenControl {
    static let key = "screenControl.enabled"
    static let botsKey = "screenControl.botsHeadless"
    /// The owner's own switch: on unless turned off (Headless Mode off).
    static var ownerAllowed: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
    /// Headless for Ish Bots: on unless the owner turned it off.
    static var botsHeadless: Bool { UserDefaults.standard.object(forKey: botsKey) as? Bool ?? true }
    static func setBotsHeadless(_ on: Bool) { UserDefaults.standard.set(on, forKey: botsKey) }
    /// Bots' tasks running headless now. While one runs, no step reads or touches the screen and the
    /// iPhone is not unlocked for a task.
    private static let headlessTasks = OSAllocatedUnfairLock(initialState: 0)
    static var botTaskHeadless: Bool { headlessTasks.withLock { $0 > 0 } }
    static func beginHeadlessTask() { headlessTasks.withLock { $0 += 1 } }
    static func endHeadlessTask() { headlessTasks.withLock { $0 = max(0, $0 - 1) } }
    /// A step may read or touch the screen now.
    static var allowed: Bool { ownerAllowed && !botTaskHeadless }
    static func set(_ on: Bool) { UserDefaults.standard.set(on, forKey: key) }
    /// The tools that read or touch the screen, or only make sense with it: not offered to the model while off.
    static let screenTools: Set<String> = ["look", "do", "open_app", "get_screenshot", "find_app", "count_messages",
                                           "wait_for_counted_scroll_reply", "hide_live_activity"]
    /// The steps refused while off, before the automation session is started.
    static let refusedSteps: Set<String> = ["look", "do", "open_app", "count_messages", "wait_for_counted_scroll_reply"]
    static func keeps(_ tool: String) -> Bool { allowed || !screenTools.contains(tool) }
    static let refusal = "not_sent: Ishoki is headless right now (Settings › Headless Mode, or Headless for Ish Bots for a bot's task), so it does not read or touch the screen. Nothing was sent. Do the task another way: the phone tools (calendar_events, reminders_list, contacts_search, phone_location, photos_find and the others reach the iPhone's own data without the screen), the web tools, or ishbots__ask_bot (the Ish Bots connector) to hand it to one of the owner's bots. If none can do it, say plainly that it needs the screen (Headless Mode off)."
    /// Added to a task's instructions while off.
    static let note = "\n\nIshoki is headless on this iPhone: the owner turned Headless Mode on, so you cannot see, open or touch any app on the iPhone's screen, and phone steps are refused. Get the task done another way: the phone tools (calendar_events, calendar_add_event, reminders_list, reminders_add, contacts_search, phone_location, photos_find and the others) for the iPhone's own Calendar, Reminders, Contacts, location and Photos, which they reach without the screen; the web tools (Ishoki's own browser, which is not on the screen) for websites; and the Ish Bots connector (ishbots__list_bots, ishbots__ask_bot, ishbots__check_bot) to hand anything that needs an app or an account to one of the owner's bots, which work on their own computers and accounts. Write the bot's message as the whole task. If neither can do it, say plainly that it needs the screen (Settings › Headless Mode off)."
    /// Added to a bot's task while Headless for Ish Bots is on.
    static let botNote = "\n\nThis task came from one of the owner's Ish Bots bots, and such tasks run headless on this iPhone (Settings › Headless for Ish Bots): you cannot see, open or touch any app on the screen, and phone steps are refused. Find what is asked with the phone tools (calendar_events, reminders_list, contacts_search, phone_location, photos_find and the others reach the iPhone's own Calendar, Reminders, Contacts, location and Photos without the screen), Screen History, memory and the web tools, then answer with exactly what was found, complete enough for the bot to use it. The owner is not watching, so do not ask them anything. If it can only be found on the screen, say so plainly."
    /// The task's instructions, with the note while headless (both notes for a bot's task with Headless
    /// Mode on: the bot's note says not to ask the owner and to answer fully for the bot).
    static func noted(_ instructions: String) -> String {
        var text = instructions
        if !ownerAllowed { text += note }
        if botTaskHeadless { text += botNote }
        return text
    }
    /// How the ishoki connector (on the iMac) starts a task it sends for one of the owner's bots, as in
    /// `Task from the Ish Bots bot "Sage" (through the ishoki connector):`.
    static let botTaskMarker = "Task from the Ish Bots bot "
    static func isBotTask(_ task: String) -> Bool {
        task.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(botTaskMarker)
    }
}

struct PhoneCapabilities {
    static func isBasicTool(_ name: String) -> Bool {
        ["status", "skills", "routines", "screen_history"].contains(name)
    }

    enum Inventory: Equatable { case unknown, cached(Date), fresh(Date) }
    enum CaptureSource { case unavailable, developerConnection, localSession }
    enum InstallRoute { case computer, selfSigner }

    let imageObserved: Bool
    let sessionAuthorized: Bool
    let inventory: Inventory
    let captureConsent: Bool
    let captureSource: CaptureSource
    let installRoute: InstallRoute
    let localListening: Bool
    let relay: RelayStatus
    let developerCompanionConnected: Bool

    var canCollect: Bool { captureConsent && captureSource != .unavailable }
    var canAttemptAutomation: Bool { sessionAuthorized || imageObserved }
}

extension AppModel {
    private var historySource: PhoneCapabilities.CaptureSource {
        guard computerPrepared else { return .developerConnection }
        if LocalHistory.shared.recording, LocalHistory.shared.isAuthorized, !LocalHistory.shared.pausedForTask { return .localSession }
        return .unavailable
    }

    var capabilities: PhoneCapabilities {
        PhoneCapabilities(imageObserved: imageMounted(), sessionAuthorized: hasOpenInProcessSession,
                          inventory: InstalledApps.shared.inventoryAge, captureConsent: HistoryCapture.isEnabled,
                          captureSource: historySource,
                          installRoute: computerPrepared ? .computer : .selfSigner,
                          localListening: localListening, relay: relayStatus, developerCompanionConnected: false)
    }

    static var preparationNeeded: String {
        AppLocalization.text(LocalizedStringResource("Use Poki Setup on your computer to mount the developer disk image. You can still chat without it."))
    }
}
