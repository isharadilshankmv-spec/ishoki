import Foundation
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
enum ScreenControl {
    static let key = "screenControl.enabled"
    /// On unless the owner turned it off.
    static var allowed: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
    static func set(_ on: Bool) { UserDefaults.standard.set(on, forKey: key) }
    /// The tools that read or touch the screen, or only make sense with it: not offered to the model while off.
    static let screenTools: Set<String> = ["look", "do", "open_app", "get_screenshot", "find_app", "count_messages",
                                           "wait_for_counted_scroll_reply", "hide_live_activity"]
    /// The steps refused while off, before the automation session is started.
    static let refusedSteps: Set<String> = ["look", "do", "open_app", "count_messages", "wait_for_counted_scroll_reply"]
    static func keeps(_ tool: String) -> Bool { allowed || !screenTools.contains(tool) }
    static let refusal = "not_sent: Screen Control is off on this iPhone (Ishoki › Settings › Screen Control), so Ishoki does not read or touch the screen. Nothing was sent. Do the task another way: the phone tools (calendar_events, reminders_list, contacts_search, phone_location, photos_find and the others reach the iPhone's own data without the screen), the web tools, or ishbots__ask_bot (the Ish Bots connector) to hand it to one of the owner's bots. If none can do it, tell the owner it needs Screen Control on."
    /// Added to a task's instructions while off.
    static let note = "\n\nScreen Control is off on this iPhone. The owner turned it off, so you cannot see, open or touch any app on the iPhone's screen, and phone steps are refused. Get the task done another way: the phone tools (calendar_events, calendar_add_event, reminders_list, reminders_add, contacts_search, phone_location, photos_find and the others) for the iPhone's own Calendar, Reminders, Contacts, location and Photos, which they reach without the screen; the web tools (Ishoki's own browser, which is not on the screen) for websites; and the Ish Bots connector (ishbots__list_bots, ishbots__ask_bot, ishbots__check_bot) to hand anything that needs an app or an account to one of the owner's bots, which work on their own computers and accounts. Write the bot's message as the whole task. If neither can do it, say plainly that it needs Screen Control on (Settings › Screen Control)."
    /// The task's instructions, with the note while off.
    static func noted(_ instructions: String) -> String { allowed ? instructions : instructions + note }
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
