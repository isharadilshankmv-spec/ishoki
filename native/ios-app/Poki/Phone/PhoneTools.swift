import Contacts
import CoreLocation
import EventKit
import Foundation
import Photos
import PiSwiftAgent
import PiSwiftAI
import UIKit

/// Tools that use this iPhone without its screen (the owner, Dec 24 2026: "get things done on the phone
/// headlessly without really opening or tapping things on the phone"). Apple lets an app reach some of
/// the phone's own data directly: Calendar, Reminders, Contacts, Photos and the location. Nothing opens
/// and nothing is tapped; they work in the background and with the iPhone locked (once it has been
/// unlocked since it started). Adding or changing something goes through Ishoki's approvals, as a
/// connector's change does. They are offered beside the connectors' tools in every chat, with Screen
/// Control on or off. iOS asks the owner once for each (Settings › Phone Access).
@MainActor
enum PhoneTools {
    typealias Clearance = ConnectorTools.Clearance
    typealias Spec = PhoneToolSpec
    typealias RangeProblem = PhoneRangeProblem
    typealias ReminderInfo = PhoneReminder
    typealias ContactQuery = PhoneContactQuery
    typealias Fix = PhoneFix


    static var names: [String] { specs.map(\.name) }

    static let instructions = "Phone tools (no screen): calendar_events, calendar_add_event and calendar_delete_event, reminders_list, reminders_add and reminders_complete, contacts_search, phone_location and photos_find read and change this iPhone's own Calendar, Reminders, Contacts, location and Photos directly, without opening an app or touching the screen, also while the iPhone is locked. Prefer them to opening those apps. Times are in the iPhone's time zone, written as ISO 8601 (2026-12-25 or 2026-12-25T14:30)."

    static func tools(clear: @escaping Clearance) -> [AgentTool] {
        specs.map { (spec: PhoneToolSpec) -> AgentTool in
            let name = spec.name
            return AgentTool(label: spec.label, name: name, description: spec.description,
                             parameters: spec.schema.mapValues { AnyCodable($0) }) { _, params, _, _ in
                let args = PhoneArgs(params)
                let started = Date()
                let result = await PhoneTools.run(name, args, clear: clear)
                let line = "\(name): \(result.isError == true ? "error" : "ok") in \(Int(Date().timeIntervalSince(started) * 1000)) ms"
                await MainActor.run { AppLog.shared.add("phone", line) }
                return result
            }
        }
    }

    static func run(_ name: String, _ args: PhoneArgs, clear: Clearance) async -> AgentToolResult {
        switch name {
        case "calendar_events": return await calendarEvents(args)
        case "calendar_add_event": return await calendarAdd(args, clear: clear)
        case "calendar_delete_event": return await calendarDelete(args, clear: clear)
        case "reminders_list": return await remindersList(args)
        case "reminders_add": return await remindersAdd(args, clear: clear)
        case "reminders_complete": return await remindersComplete(args, clear: clear)
        case "contacts_search": return await contactsSearch(args)
        case "phone_location": return await phoneLocation()
        case "photos_find": return await photosFind(args)
        default: return text("Unknown phone tool \(name).", error: true)
        }
    }

    // MARK: Specs

    private nonisolated static func object(_ properties: [String: Any], _ required: [String]) -> [String: Any] {
        ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
    }
    private nonisolated static func string(_ about: String) -> [String: Any] { ["type": "string", "description": about] }
    private nonisolated static func integer(_ about: String, _ low: Int, _ high: Int) -> [String: Any] {
        ["type": "integer", "minimum": low, "maximum": high, "description": about]
    }
    private nonisolated static func boolean(_ about: String) -> [String: Any] { ["type": "boolean", "description": about] }

    static let specs: [Spec] = [
        Spec(name: "calendar_events", label: "Read Calendar",
             description: "List events in this iPhone's Calendar between two times (default: now to 7 days ahead), optionally only those whose title, place or notes contain query. Gives each event's id, times, title, place and calendar.",
             schema: object(["from": string("Start, ISO 8601 (2026-12-25 or 2026-12-25T09:00). A date alone is that whole day."),
                             "to": string("End, ISO 8601. Default: the end of from's day, or 7 days ahead."),
                             "query": string("Only events containing these words."),
                             "limit": integer("At most this many (default 30).", 1, 100)], [])),
        Spec(name: "calendar_add_event", label: "Add to Calendar",
             description: "Add an event to this iPhone's Calendar (asks the owner first when Approvals ask for changes).",
             schema: object(["title": string("The event's title."),
                             "start": string("Start, ISO 8601. A date alone makes an all-day event."),
                             "end": string("End, ISO 8601. Default: an hour after start (all-day: the same day)."),
                             "all_day": boolean("An all-day event."),
                             "location": string("Where."),
                             "notes": string("Notes."),
                             "calendar": string("The calendar's name. Default: the iPhone's default calendar."),
                             "alert_minutes_before": integer("An alert this many minutes before.", 0, 40320)], ["title", "start"])),
        Spec(name: "calendar_delete_event", label: "Delete from Calendar",
             description: "Delete one event (one occurrence of a repeating event) from this iPhone's Calendar by the id calendar_events gave (asks the owner first when Approvals ask for changes).",
             schema: object(["id": string("The event's id from calendar_events."),
                             "start": string("The occurrence's start, ISO 8601, from calendar_events. Needed for a repeating event.")], ["id"])),
        Spec(name: "reminders_list", label: "Read Reminders",
             description: "List reminders from this iPhone's Reminders: open ones by default, optionally one list, those containing query, or completed ones too.",
             schema: object(["list": string("Only this list."),
                             "query": string("Only reminders containing these words."),
                             "include_completed": boolean("Also completed reminders."),
                             "limit": integer("At most this many (default 50).", 1, 200)], [])),
        Spec(name: "reminders_add", label: "Add a Reminder",
             description: "Add a reminder to this iPhone's Reminders, with an optional due date or time (a time also alerts then). Asks the owner first when Approvals ask for changes.",
             schema: object(["title": string("What to be reminded of."),
                             "due": string("When, ISO 8601: a date, or a date and time (alerts at that time)."),
                             "notes": string("Notes."),
                             "list": string("The list's name. Default: the iPhone's default list.")], ["title"])),
        Spec(name: "reminders_complete", label: "Complete a Reminder",
             description: "Mark a reminder done (or not done) by the id reminders_list gave. Asks the owner first when Approvals ask for changes.",
             schema: object(["id": string("The reminder's id from reminders_list."),
                             "done": boolean("true (default) to complete it, false to open it again.")], ["id"])),
        Spec(name: "contacts_search", label: "Search Contacts",
             description: "Find people in this iPhone's Contacts by name, phone number or email address. Gives their names, phone numbers, email addresses, company and birthday.",
             schema: object(["query": string("A name, a phone number or an email address."),
                             "limit": integer("At most this many (default 10).", 1, 50)], ["query"])),
        Spec(name: "phone_location", label: "Where This iPhone Is",
             description: "Where this iPhone is now: coordinates, accuracy, how old the fix is, and the place's address when it can be found.",
             schema: object([:], [])),
        Spec(name: "photos_find", label: "Find Photos",
             description: "The newest photos in this iPhone's Photos, optionally taken between two times, as small pictures you can see, with when each was taken.",
             schema: object(["from": string("Taken at or after, ISO 8601."),
                             "to": string("Taken before, ISO 8601. A date alone counts its whole day."),
                             "limit": integer("How many (default 4).", 1, 8)], [])),
    ]

    // MARK: Results

    nonisolated static func text(_ words: String, error: Bool = false) -> AgentToolResult {
        AgentToolResult(content: [.text(TextContent(text: words))], isError: error)
    }

    private static func notApproved(_ what: String) -> AgentToolResult {
        text("The owner did not approve this (\(what)). Nothing was changed.", error: true)
    }

    // MARK: Dates

    /// A time the model wrote: ISO 8601 with or without a time zone ("2026-12-25", "2026-12-25T14:00",
    /// "2026-12-25 14:00", "2026-12-25T14:00:00+11:00"), or today, tomorrow, yesterday, now. A date alone
    /// is that day's start, and `hasTime` is false.
    nonisolated static func parseDate(_ text: String, now: Date = Date(), timeZone: TimeZone = .current) -> (date: Date, hasTime: Bool)? {
        let given = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !given.isEmpty else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        switch given.lowercased() {
        case "now": return (now, true)
        case "today": return (calendar.startOfDay(for: now), false)
        case "tomorrow": return calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)).map { (date: $0, hasTime: false) }
        case "yesterday": return calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now)).map { (date: $0, hasTime: false) }
        default: break
        }
        let iso = ISO8601DateFormatter()
        let optionSets: [ISO8601DateFormatter.Options] = [[.withInternetDateTime, .withFractionalSeconds], [.withInternetDateTime]]
        for options in optionSets {
            iso.formatOptions = options
            if let date = iso.date(from: given) { return (date, true) }
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = timeZone
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: given) { return (date, true) }
        }
        formatter.dateFormat = "yyyy-MM-dd"
        if let date = formatter.date(from: given) { return (date, false) }
        return nil
    }

    /// "Thu 25 Dec 2026 14:00", or without the time for an all-day item.
    nonisolated static func describe(_ date: Date, withTime: Bool = true, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = withTime ? "EEE d MMM yyyy HH:mm" : "EEE d MMM yyyy"
        return formatter.string(from: date)
    }

    /// "2026-12-25T14:00" in the iPhone's time zone, as the tools take it back.
    nonisolated static func isoLocal(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return formatter.string(from: date)
    }

    private static var nowLine: String {
        "Now: \(describe(Date())) (\(TimeZone.current.identifier))."
    }

    /// The range a read covers: from and to as given; a date-only from without to is its whole day.
    nonisolated static func range(from: String?, to: String?, defaultDays: Int, now: Date = Date(), timeZone: TimeZone = .current) -> Result<(Date, Date), PhoneRangeProblem> {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var start = now
        var dayOnly = false
        if let from {
            guard let parsed = parseDate(from, now: now, timeZone: timeZone) else { return .failure(.unreadable(from)) }
            start = parsed.date
            dayOnly = !parsed.hasTime
        }
        var end: Date
        if let to {
            guard let parsed = parseDate(to, now: now, timeZone: timeZone) else { return .failure(.unreadable(to)) }
            end = parsed.hasTime ? parsed.date : (calendar.date(byAdding: .day, value: 1, to: parsed.date) ?? parsed.date)
        } else if dayOnly {
            end = calendar.date(byAdding: .day, value: 1, to: start) ?? start
        } else {
            end = calendar.date(byAdding: .day, value: defaultDays, to: start) ?? start
        }
        guard end > start else { return .failure(.backwards) }
        if end.timeIntervalSince(start) > 366 * 86_400 { end = start.addingTimeInterval(366 * 86_400) }
        return .success((start, end))
    }


    // MARK: Calendar

    private static func calendarEvents(_ args: PhoneArgs) async -> AgentToolResult {
        if let problem = await PhoneAccess.ensure(.calendar) { return text(problem, error: true) }
        let window: (Date, Date)
        switch range(from: args.text("from"), to: args.text("to"), defaultDays: 7) {
        case .success(let found): window = found
        case .failure(let problem): return text(problem.words, error: true)
        }
        let store = PhoneAccess.eventStore()
        let predicate = store.predicateForEvents(withStart: window.0, end: window.1, calendars: nil)
        var events = store.events(matching: predicate).sorted { $0.startDate < $1.startDate }
        if let query = args.text("query")?.lowercased() {
            events = events.filter { event in
                [event.title, event.location, event.notes].compactMap { $0?.lowercased() }.contains { $0.contains(query) }
            }
        }
        let limit = args.int("limit", default: 30, range: 1...100)
        let shown = events.prefix(limit)
        var lines = [nowLine, "Events from \(describe(window.0)) to \(describe(window.1)): \(events.count)\(events.count > shown.count ? ", the first \(shown.count) shown" : "")."]
        for event in shown {
            lines.append(eventLine(event))
        }
        if events.isEmpty { lines.append("None.") }
        return text(lines.joined(separator: "\n"))
    }

    private static func eventLine(_ event: EKEvent) -> String {
        let when: String
        if event.isAllDay {
            let last = event.endDate.addingTimeInterval(-1)
            let first = describe(event.startDate, withTime: false)
            let lastDay = describe(last, withTime: false)
            when = first == lastDay ? "\(first), all day" : "\(first) to \(lastDay), all day"
        } else {
            let sameDay = Calendar.current.isDate(event.startDate, inSameDayAs: event.endDate)
            let endText = sameDay ? isoLocal(event.endDate).suffix(5).description : describe(event.endDate)
            when = "\(describe(event.startDate))–\(endText)"
        }
        var line = "- \(when): \(event.title ?? "(no title)")"
        if let location = event.location, !location.isEmpty { line += " @ \(location)" }
        line += " [calendar \(event.calendar?.title ?? "?")"
        if event.hasRecurrenceRules { line += ", repeats" }
        line += "; id \(event.eventIdentifier ?? "?"), start \(isoLocal(event.startDate))]"
        if let notes = event.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            line += "\n  notes: \(String(notes.prefix(200)).replacingOccurrences(of: "\n", with: " "))"
        }
        return line
    }

    private static func calendarAdd(_ args: PhoneArgs, clear: Clearance) async -> AgentToolResult {
        guard let title = args.text("title") else { return text("Give the event a title.", error: true) }
        guard let startText = args.text("start"), let start = parseDate(startText) else {
            return text("Give the start as ISO 8601, e.g. 2026-12-25T14:30 (or 2026-12-25 for all day).", error: true)
        }
        let allDay = args.flag("all_day") ?? !start.hasTime
        let end: Date
        if let endText = args.text("end") {
            guard let parsed = parseDate(endText) else { return text(RangeProblem.unreadable(endText).words, error: true) }
            end = parsed.date
        } else {
            end = allDay ? start.date : start.date.addingTimeInterval(3600)
        }
        if !allDay, end <= start.date { return text(RangeProblem.backwards.words, error: true) }
        if allDay, end < start.date { return text(RangeProblem.backwards.words, error: true) }
        if let problem = await PhoneAccess.ensure(.calendar) { return text(problem, error: true) }
        let store = PhoneAccess.eventStore()
        let target: EKCalendar
        if let name = args.text("calendar") {
            let writable = store.calendars(for: .event).filter(\.allowsContentModifications)
            guard let found = writable.first(where: { $0.title.caseInsensitiveCompare(name) == .orderedSame }) else {
                return text("No calendar called \"\(name)\" can be changed. The calendars: \(writable.map(\.title).joined(separator: ", ")).", error: true)
            }
            target = found
        } else {
            guard let fallback = store.defaultCalendarForNewEvents else { return text("This iPhone has no default calendar. Name one with calendar.", error: true) }
            target = fallback
        }
        let when = allDay ? "\(describe(start.date, withTime: false)), all day" : describe(start.date)
        let summary = "Add “\(title)” to \(target.title) on \(when)"
        guard await clear(AppLocalization.text("Calendar"), summary, false) else { return notApproved(summary) }
        let event = EKEvent(eventStore: store)
        event.title = title
        event.calendar = target
        event.isAllDay = allDay
        event.startDate = start.date
        event.endDate = end
        event.location = args.text("location")
        event.notes = args.text("notes")
        if let minutes = args.number("alert_minutes_before") {
            event.addAlarm(EKAlarm(relativeOffset: -max(0, minutes) * 60))
        }
        do {
            try store.save(event, span: .thisEvent, commit: true)
        } catch {
            return text("Calendar did not save it: \(error.localizedDescription)", error: true)
        }
        return text("Added to \(target.title):\n\(eventLine(event))")
    }

    private static func calendarDelete(_ args: PhoneArgs, clear: Clearance) async -> AgentToolResult {
        guard let id = args.text("id") else { return text("Give the event's id from calendar_events.", error: true) }
        if let problem = await PhoneAccess.ensure(.calendar) { return text(problem, error: true) }
        let store = PhoneAccess.eventStore()
        let found: EKEvent?
        if let startText = args.text("start") {
            guard let start = parseDate(startText) else { return text(RangeProblem.unreadable(startText).words, error: true) }
            let predicate = store.predicateForEvents(withStart: start.date.addingTimeInterval(-86_400), end: start.date.addingTimeInterval(86_400), calendars: nil)
            found = store.events(matching: predicate)
                .filter { $0.eventIdentifier == id }
                .min { abs($0.startDate.timeIntervalSince(start.date)) < abs($1.startDate.timeIntervalSince(start.date)) }
        } else {
            found = store.event(withIdentifier: id)
            if let repeating = found, repeating.hasRecurrenceRules {
                return text("That is a repeating event. Give the start of the occurrence to delete (from calendar_events), so only that one goes.", error: true)
            }
        }
        guard let event = found else { return text("No event with that id\(args.text("start") == nil ? "" : " near that start"). Read calendar_events again for the id.", error: true) }
        guard event.calendar?.allowsContentModifications != false else {
            return text("The calendar \(event.calendar?.title ?? "") cannot be changed from this iPhone.", error: true)
        }
        let summary = "Delete “\(event.title ?? "event")” on \(describe(event.startDate, withTime: !event.isAllDay)) from \(event.calendar?.title ?? "Calendar")"
        guard await clear(AppLocalization.text("Calendar"), summary, false) else { return notApproved(summary) }
        let line = eventLine(event)
        do {
            try store.remove(event, span: .thisEvent, commit: true)
        } catch {
            return text("Calendar did not delete it: \(error.localizedDescription)", error: true)
        }
        return text("Deleted:\n\(line)")
    }

    // MARK: Reminders


    private static func fetchReminders(_ store: EKEventStore, _ predicate: NSPredicate) async -> [PhoneReminder] {
        await withCheckedContinuation { (done: CheckedContinuation<[PhoneReminder], Never>) in
            _ = store.fetchReminders(matching: predicate) { found in
                done.resume(returning: (found ?? []).map { PhoneReminder($0) })
            }
        }
    }

    private static func remindersList(_ args: PhoneArgs) async -> AgentToolResult {
        if let problem = await PhoneAccess.ensure(.reminders) { return text(problem, error: true) }
        let store = PhoneAccess.eventStore()
        var lists: [EKCalendar]? = nil
        if let name = args.text("list") {
            let all = store.calendars(for: .reminder)
            let found = all.filter { $0.title.caseInsensitiveCompare(name) == .orderedSame }
            guard !found.isEmpty else { return text("No list called \"\(name)\". The lists: \(all.map(\.title).joined(separator: ", ")).", error: true) }
            lists = found
        }
        let includeDone = args.flag("include_completed") ?? false
        let predicate = includeDone
            ? store.predicateForReminders(in: lists)
            : store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: lists)
        var found = await fetchReminders(store, predicate)
        if let query = args.text("query")?.lowercased() {
            found = found.filter { $0.title.lowercased().contains(query) || ($0.notes?.lowercased().contains(query) ?? false) }
        }
        found = sortReminders(found)
        let limit = args.int("limit", default: 50, range: 1...200)
        let shown = found.prefix(limit)
        var lines = [nowLine, "\(includeDone ? "Reminders" : "Open reminders"): \(found.count)\(found.count > shown.count ? ", the first \(shown.count) shown" : "")."]
        lines += shown.map(\.line)
        if found.isEmpty { lines.append("None.") }
        return text(lines.joined(separator: "\n"))
    }

    /// Open before done; then by due date (none last); then by title.
    nonisolated static func sortReminders(_ list: [PhoneReminder]) -> [PhoneReminder] {
        list.sorted { a, b in
            if a.completed != b.completed { return !a.completed }
            switch (a.due, b.due) {
            case let (x?, y?) where x != y: return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
            }
        }
    }

    private static func remindersAdd(_ args: PhoneArgs, clear: Clearance) async -> AgentToolResult {
        guard let title = args.text("title") else { return text("Say what the reminder is.", error: true) }
        var due: (date: Date, hasTime: Bool)?
        if let dueText = args.text("due") {
            guard let parsed = parseDate(dueText) else { return text(RangeProblem.unreadable(dueText).words, error: true) }
            due = parsed
        }
        if let problem = await PhoneAccess.ensure(.reminders) { return text(problem, error: true) }
        let store = PhoneAccess.eventStore()
        let target: EKCalendar
        if let name = args.text("list") {
            let writable = store.calendars(for: .reminder).filter(\.allowsContentModifications)
            guard let found = writable.first(where: { $0.title.caseInsensitiveCompare(name) == .orderedSame }) else {
                return text("No list called \"\(name)\" can be changed. The lists: \(writable.map(\.title).joined(separator: ", ")).", error: true)
            }
            target = found
        } else {
            guard let fallback = store.defaultCalendarForNewReminders() else { return text("This iPhone has no default Reminders list. Name one with list.", error: true) }
            target = fallback
        }
        let whenText = due.map { ", due \(describe($0.date, withTime: $0.hasTime))" } ?? ""
        let summary = "Add the reminder “\(title)” to \(target.title)\(whenText)"
        guard await clear(AppLocalization.text("Reminders"), summary, false) else { return notApproved(summary) }
        let reminder = EKReminder(eventStore: store)
        reminder.title = title
        reminder.calendar = target
        reminder.notes = args.text("notes")
        if let due {
            let fields: Set<Calendar.Component> = due.hasTime ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day]
            reminder.dueDateComponents = Calendar.current.dateComponents(fields, from: due.date)
            if due.hasTime { reminder.addAlarm(EKAlarm(absoluteDate: due.date)) }
        }
        do {
            try store.save(reminder, commit: true)
        } catch {
            return text("Reminders did not save it: \(error.localizedDescription)", error: true)
        }
        return text("Added:\n\(ReminderInfo(reminder).line)")
    }

    private static func remindersComplete(_ args: PhoneArgs, clear: Clearance) async -> AgentToolResult {
        guard let id = args.text("id") else { return text("Give the reminder's id from reminders_list.", error: true) }
        if let problem = await PhoneAccess.ensure(.reminders) { return text(problem, error: true) }
        let store = PhoneAccess.eventStore()
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else {
            return text("No reminder with that id. Read reminders_list again for the id.", error: true)
        }
        let done = args.flag("done") ?? true
        let summary = "\(done ? "Complete" : "Open again") the reminder “\(reminder.title ?? "reminder")”"
        guard await clear(AppLocalization.text("Reminders"), summary, false) else { return notApproved(summary) }
        reminder.isCompleted = done
        do {
            try store.save(reminder, commit: true)
        } catch {
            return text("Reminders did not save it: \(error.localizedDescription)", error: true)
        }
        return text("\(done ? "Completed" : "Opened again"):\n\(ReminderInfo(reminder).line)")
    }

    // MARK: Contacts


    nonisolated static func contactQuery(_ text: String) -> PhoneContactQuery {
        if text.contains("@") { return .email }
        let digits = text.filter(\.isNumber).count
        let allowed = CharacterSet(charactersIn: "0123456789+()-. ")
        if digits >= 5, text.unicodeScalars.allSatisfy({ allowed.contains($0) }) { return .phone }
        return .name
    }

    private static func contactsSearch(_ args: PhoneArgs) async -> AgentToolResult {
        guard let query = args.text("query") else { return text("Say who to look for: a name, a phone number or an email address.", error: true) }
        if let problem = await PhoneAccess.ensure(.contacts) { return text(problem, error: true) }
        let store = CNContactStore()
        let keys: [CNKeyDescriptor] = [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactOrganizationNameKey as CNKeyDescriptor,
            CNContactJobTitleKey as CNKeyDescriptor,
            CNContactNicknameKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
            CNContactBirthdayKey as CNKeyDescriptor,
        ]
        let predicate: NSPredicate = switch contactQuery(query) {
        case .email: CNContact.predicateForContacts(matchingEmailAddress: query)
        case .phone: CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: query))
        case .name: CNContact.predicateForContacts(matchingName: query)
        }
        let found: [CNContact]
        do {
            found = try store.unifiedContacts(matching: predicate, keysToFetch: keys)
        } catch {
            return text("Contacts did not answer: \(error.localizedDescription)", error: true)
        }
        let limit = args.int("limit", default: 10, range: 1...50)
        guard !found.isEmpty else { return text("No contact matches \"\(query)\".") }
        var lines = ["Contacts matching \"\(query)\": \(found.count)\(found.count > limit ? ", the first \(limit) shown" : "")."]
        for contact in found.prefix(limit) {
            let name = CNContactFormatter.string(from: contact, style: .fullName) ?? contact.organizationName
            var line = "- \(name.isEmpty ? "(no name)" : name)"
            if !contact.nickname.isEmpty { line += " (\(contact.nickname))" }
            let work = [contact.jobTitle, contact.organizationName].filter { !$0.isEmpty }.joined(separator: ", ")
            if !work.isEmpty { line += ", \(work)" }
            for number in contact.phoneNumbers {
                line += "\n  phone \(label(number.label)): \(number.value.stringValue)"
            }
            for email in contact.emailAddresses {
                line += "\n  email \(label(email.label)): \(email.value as String)"
            }
            if let birthday = contact.birthday, let month = birthday.month, let day = birthday.day {
                line += "\n  birthday: \(day)/\(month)\(birthday.year.map { "/\($0)" } ?? "")"
            }
            lines.append(line)
        }
        return text(lines.joined(separator: "\n"))
    }

    private static func label(_ raw: String?) -> String {
        guard let raw else { return "other" }
        return CNLabeledValue<NSString>.localizedString(forLabel: raw)
    }

    // MARK: Location


    private static func phoneLocation() async -> AgentToolResult {
        if let problem = await PhoneAccess.ensure(.location) { return text(problem, error: true) }
        var latest = CLLocationManager().location.map { PhoneFix(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude, accuracy: $0.horizontalAccuracy, time: $0.timestamp) }
        if latest == nil || Date().timeIntervalSince(latest!.time) > 120 {
            if let fresh = await freshFix(timeout: 10) { latest = fresh }
        }
        guard let fix = latest else { return text("The iPhone did not say where it is just now. Try again in a moment.", error: true) }
        let age = Int(max(0, Date().timeIntervalSince(fix.time)))
        var lines = [
            "Coordinates: \(String(format: "%.5f", fix.latitude)), \(String(format: "%.5f", fix.longitude)) (within about \(Int(fix.accuracy.rounded())) m)",
            "Fix taken: \(describe(fix.time)) (\(age < 90 ? "\(age) s" : "\(age / 60) min") ago)",
        ]
        if let place = await placeName(fix, timeout: 8) { lines.append("Place: \(place)") }
        return text(lines.joined(separator: "\n"))
    }

    private nonisolated static func freshFix(timeout: Double) async -> PhoneFix? {
        await withTaskGroup(of: PhoneFix?.self) { group in
            group.addTask {
                do {
                    for try await update in CLLocationUpdate.liveUpdates() {
                        if let location = update.location, location.horizontalAccuracy >= 0 {
                            return PhoneFix(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude,
                                       accuracy: location.horizontalAccuracy, time: location.timestamp)
                        }
                    }
                } catch {}
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private nonisolated static func placeName(_ fix: PhoneFix, timeout: Double) async -> String? {
        await withTaskGroup(of: String?.self) { group in
            group.addTask {
                let location = CLLocation(latitude: fix.latitude, longitude: fix.longitude)
                guard let marks = try? await CLGeocoder().reverseGeocodeLocation(location), let mark = marks.first else { return nil }
                let parts = [mark.name, mark.thoroughfare.flatMap { street in mark.subThoroughfare.map { "\($0) \(street)" } ?? street },
                             mark.locality, mark.administrativeArea, mark.postalCode, mark.country]
                var seen = Set<String>()
                let kept = parts.compactMap { $0 }.filter { !$0.isEmpty && seen.insert($0).inserted }
                return kept.isEmpty ? nil : kept.joined(separator: ", ")
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    // MARK: Photos

    private static func photosFind(_ args: PhoneArgs) async -> AgentToolResult {
        if let problem = await PhoneAccess.ensure(.photos) { return text(problem, error: true) }
        let start: Date?
        let end: Date?
        switch photoWindow(from: args.text("from"), to: args.text("to")) {
        case .success(let found): start = found.0; end = found.1
        case .failure(let problem): return text(problem.words, error: true)
        }
        let options = PHFetchOptions()
        var rules = [NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)]
        if let start { rules.append(NSPredicate(format: "creationDate >= %@", start as NSDate)) }
        if let end { rules.append(NSPredicate(format: "creationDate < %@", end as NSDate)) }
        options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: rules)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let limit = args.int("limit", default: 4, range: 1...8)
        options.fetchLimit = limit
        let assets = PHAsset.fetchAssets(with: options)
        guard assets.count > 0 else { return text("No photos\(start == nil ? "" : " taken then").") }
        var lines = ["Photos, newest first: \(assets.count)."]
        var pictures: [ContentBlock] = []
        for index in 0..<assets.count {
            let asset = assets.object(at: index)
            var line = "\(index + 1). taken \(asset.creationDate.map { describe($0) } ?? "at an unknown time"), \(asset.pixelWidth)×\(asset.pixelHeight)"
            if asset.isFavorite { line += ", favourite" }
            if let jpeg = await thumbnail(asset) {
                pictures.append(.image(ImageContent(data: jpeg.base64EncodedString(), mimeType: "image/jpeg")))
            } else {
                line += " (its picture could not be loaded, it may be only in iCloud)"
            }
            lines.append(line)
        }
        var content: [ContentBlock] = [.text(TextContent(text: lines.joined(separator: "\n")))]
        content += pictures
        return AgentToolResult(content: content, isError: false)
    }


    /// When photos may have been taken: either end may be open. A date-only end counts its whole day.
    nonisolated static func photoWindow(from: String?, to: String?, now: Date = Date(), timeZone: TimeZone = .current) -> Result<(Date?, Date?), PhoneRangeProblem> {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var start: Date?
        var end: Date?
        if let from {
            guard let parsed = parseDate(from, now: now, timeZone: timeZone) else { return .failure(.unreadable(from)) }
            start = parsed.date
        }
        if let to {
            guard let parsed = parseDate(to, now: now, timeZone: timeZone) else { return .failure(.unreadable(to)) }
            end = parsed.hasTime ? parsed.date : (calendar.date(byAdding: .day, value: 1, to: parsed.date) ?? parsed.date)
        }
        if let start, let end, end <= start { return .failure(.backwards) }
        return .success((start, end))
    }

    /// A small JPEG of the photo; nil when it cannot be had within 20 seconds (an iCloud-only photo on a slow network).
    private static func thumbnail(_ asset: PHAsset) async -> Data? {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        options.isSynchronous = false
        let once = PhoneOnce()
        return await withCheckedContinuation { (done: CheckedContinuation<Data?, Never>) in
            let request = PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 768, height: 768),
                                                                contentMode: .aspectFit, options: options) { image, info in
                if (info?[PHImageResultIsDegradedKey] as? Bool) == true { return }
                guard once.take() else { return }
                done.resume(returning: image?.jpegData(compressionQuality: 0.6))
            }
            Task {
                try? await Task.sleep(for: .seconds(20))
                guard once.take() else { return }
                PHImageManager.default().cancelImageRequest(request)
                done.resume(returning: nil)
            }
        }
    }
}

/// A phone tool's arguments as plain values, so they can cross to the main actor.
struct PhoneArgs: Sendable {
    var strings: [String: String] = [:]
    var numbers: [String: Double] = [:]
    var bools: [String: Bool] = [:]

    init(_ params: [String: AnyCodable]) {
        for (key, raw) in params {
            let value = raw.value
            // By the value's own type: a boolean is never taken for a number, nor a number for a boolean.
            if let text = value as? String {
                strings[key] = text
            } else if type(of: value) == Bool.self, let flag = value as? Bool {
                bools[key] = flag
            } else if type(of: value) == Int.self, let whole = value as? Int {
                numbers[key] = Double(whole)
            } else if type(of: value) == Double.self, let real = value as? Double {
                numbers[key] = real
            }
        }
    }

    init(strings: [String: String] = [:], numbers: [String: Double] = [:], bools: [String: Bool] = [:]) {
        self.strings = strings
        self.numbers = numbers
        self.bools = bools
    }

    /// The text, trimmed; nil when missing or empty.
    func text(_ key: String) -> String? {
        guard let value = strings[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    /// A number given as a number or as digits.
    func number(_ key: String) -> Double? {
        numbers[key] ?? text(key).flatMap { Double($0) }
    }

    func int(_ key: String, default fallback: Int, range: ClosedRange<Int>) -> Int {
        guard let value = number(key), value.isFinite else { return fallback }
        return min(max(Int(value.rounded()), range.lowerBound), range.upperBound)
    }

    /// true or false, also when written as a word.
    func flag(_ key: String) -> Bool? {
        if let value = bools[key] { return value }
        guard let word = text(key)?.lowercased() else { return nil }
        if ["true", "yes", "1"].contains(word) { return true }
        if ["false", "no", "0"].contains(word) { return false }
        return nil
    }
}

/// One phone tool as the model sees it.
struct PhoneToolSpec {
    let name: String
    let label: String
    let description: String
    let schema: [String: Any]
}

/// Why a time range could not be read.
enum PhoneRangeProblem: Error, Equatable {
    case unreadable(String)
    case backwards
    var words: String {
        switch self {
        case .unreadable(let given): "\"\(given)\" is not a time I can read. Write it as ISO 8601, e.g. 2026-12-25 or 2026-12-25T14:30."
        case .backwards: "The end comes before the start."
        }
    }
}

/// A reminder as the tools show it, read off EventKit's object on whatever thread it answers on.
struct PhoneReminder: Sendable {
    let id: String
    let title: String
    let list: String
    let due: Date?
    let dueHasTime: Bool
    let completed: Bool
    let completedAt: Date?
    let notes: String?

    init(_ reminder: EKReminder) {
        id = reminder.calendarItemIdentifier
        title = reminder.title ?? "(no title)"
        list = reminder.calendar?.title ?? "?"
        let components = reminder.dueDateComponents
        due = components.flatMap { Calendar.current.date(from: $0) }
        dueHasTime = components?.hour != nil
        completed = reminder.isCompleted
        completedAt = reminder.completionDate
        notes = reminder.notes?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    init(id: String, title: String, list: String, due: Date?, dueHasTime: Bool, completed: Bool, completedAt: Date?, notes: String?) {
        self.id = id
        self.title = title
        self.list = list
        self.due = due
        self.dueHasTime = dueHasTime
        self.completed = completed
        self.completedAt = completedAt
        self.notes = notes
    }

    var line: String {
        var line = "- [\(completed ? "x" : " ")] \(title)"
        if let due { line += ", due \(PhoneTools.describe(due, withTime: dueHasTime))" }
        line += " [list \(list); id \(id)]"
        if let notes, !notes.isEmpty { line += "\n  notes: \(String(notes.prefix(200)).replacingOccurrences(of: "\n", with: " "))" }
        return line
    }
}

/// What a contacts query is.
enum PhoneContactQuery: Equatable { case name, phone, email }

/// A location fix, plain values.
struct PhoneFix: Sendable {
    let latitude: Double
    let longitude: Double
    let accuracy: Double
    let time: Date
}

/// Resumes a continuation only once.
final class PhoneOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var taken = false
    func take() -> Bool { lock.withLock { if taken { return false }; taken = true; return true } }
}

