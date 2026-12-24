import Foundation
import PiSwiftAgent
import PiSwiftAI
import XCTest
@testable import Poki

/// The phone tools (PhoneTools): the iPhone's own Calendar, Reminders, Contacts, Photos and location
/// without the screen. These check what needs no iOS permission: reading times and ranges, arguments,
/// contact queries, sorting, the tool list itself, and that Screen Control never withholds them.
@MainActor
final class PhoneToolsTests: XCTestCase {
    private let zone = TimeZone(identifier: "Asia/Tokyo")!
    /// Thu 24 Dec 2026 15:00 in Tokyo (UTC+9, no daylight saving).
    private var now: Date { Date(timeIntervalSince1970: 1_798_092_000) }

    private func local(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    func testTheReferenceTimeIsChristmasEveAfternoon() {
        XCTAssertEqual(PhoneTools.describe(now, timeZone: zone), "Thu 24 Dec 2026 15:00")
    }

    func testDatesAreReadInEveryFormTheModelWrites() throws {
        let day = try XCTUnwrap(PhoneTools.parseDate("2026-12-25", now: now, timeZone: zone))
        XCTAssertEqual(day.date, local(2026, 12, 25))
        XCTAssertFalse(day.hasTime)
        let time = try XCTUnwrap(PhoneTools.parseDate("2026-12-25T14:30", now: now, timeZone: zone))
        XCTAssertEqual(time.date, local(2026, 12, 25, 14, 30))
        XCTAssertTrue(time.hasTime)
        XCTAssertEqual(PhoneTools.parseDate("2026-12-25 14:30", now: now, timeZone: zone)?.date, local(2026, 12, 25, 14, 30))
        XCTAssertEqual(PhoneTools.parseDate("2026-12-25T14:30:15", now: now, timeZone: zone)?.date, local(2026, 12, 25, 14, 30).addingTimeInterval(15))
        XCTAssertEqual(PhoneTools.parseDate("2026-12-25T05:30:00Z", now: now, timeZone: zone)?.date, local(2026, 12, 25, 14, 30))
        XCTAssertEqual(PhoneTools.parseDate("2026-12-25T14:30:00+09:00", now: now, timeZone: zone)?.date, local(2026, 12, 25, 14, 30))
        XCTAssertEqual(PhoneTools.parseDate(" tomorrow ", now: now, timeZone: zone)?.date, local(2026, 12, 25))
        XCTAssertEqual(PhoneTools.parseDate("today", now: now, timeZone: zone)?.date, local(2026, 12, 24))
        XCTAssertEqual(PhoneTools.parseDate("yesterday", now: now, timeZone: zone)?.hasTime, false)
        XCTAssertEqual(PhoneTools.parseDate("now", now: now, timeZone: zone)?.date, now)
        XCTAssertNil(PhoneTools.parseDate("next Tuesday-ish", now: now, timeZone: zone))
        XCTAssertNil(PhoneTools.parseDate("  ", now: now, timeZone: zone))
        XCTAssertNil(PhoneTools.parseDate("2026-13-45", now: now, timeZone: zone))
    }

    func testWrittenTimesReadBackAsTheSameTime() {
        let when = local(2027, 1, 3, 9, 5)
        XCTAssertEqual(PhoneTools.isoLocal(when, timeZone: zone), "2027-01-03T09:05")
        XCTAssertEqual(PhoneTools.parseDate(PhoneTools.isoLocal(when, timeZone: zone), now: now, timeZone: zone)?.date, when)
        XCTAssertEqual(PhoneTools.describe(when, withTime: false, timeZone: zone), "Sun 3 Jan 2027")
    }

    func testRanges() {
        func window(_ from: String?, _ to: String?, days: Int = 7) -> (Date, Date)? {
            if case .success(let found) = PhoneTools.range(from: from, to: to, defaultDays: days, now: now, timeZone: zone) { return found }
            return nil
        }
        // Nothing given: now to a week ahead.
        XCTAssertEqual(window(nil, nil)?.0, now)
        XCTAssertEqual(window(nil, nil)?.1, now.addingTimeInterval(7 * 86_400))
        // A date alone is its whole day.
        XCTAssertEqual(window("2026-12-25", nil)?.0, local(2026, 12, 25))
        XCTAssertEqual(window("2026-12-25", nil)?.1, local(2026, 12, 26))
        // A date-only end counts its whole day.
        XCTAssertEqual(window("2026-12-25", "2026-12-27")?.1, local(2026, 12, 28))
        XCTAssertEqual(window("2026-12-25T09:00", "2026-12-25T17:00")?.1, local(2026, 12, 25, 17))
        // Capped at a year.
        let long = window("2026-01-01", "2030-01-01")
        XCTAssertEqual(long.map { $0.1.timeIntervalSince($0.0) }, 366 * 86_400)
        func problem(_ from: String?, _ to: String?) -> PhoneRangeProblem? {
            if case .failure(let found) = PhoneTools.range(from: from, to: to, defaultDays: 7, now: now, timeZone: zone) { return found }
            return nil
        }
        XCTAssertEqual(problem("2026-12-26", "2026-12-25T10:00"), .backwards)
        XCTAssertEqual(problem("soon", nil), .unreadable("soon"))
        XCTAssertNil(problem("2026-12-25", nil))
        XCTAssertTrue(PhoneRangeProblem.unreadable("soon").words.contains("ISO 8601"))
    }

    func testPhotoWindowsMayBeOpenAtEitherEnd() {
        func window(_ from: String?, _ to: String?) -> (Date?, Date?)? {
            if case .success(let found) = PhoneTools.photoWindow(from: from, to: to, now: now, timeZone: zone) { return found }
            return nil
        }
        XCTAssertNil(window(nil, nil)?.0 ?? nil)
        XCTAssertNil(window(nil, nil)?.1 ?? nil)
        // Only an end: every photo before it, however old (no one-year cut).
        XCTAssertNil(window(nil, "2026-12-01")?.0 ?? nil)
        XCTAssertEqual(window(nil, "2026-12-01")?.1, local(2026, 12, 2))
        XCTAssertEqual(window("2020-01-01", nil)?.0, local(2020, 1, 1))
        XCTAssertNil(window("2020-01-01", nil)?.1 ?? nil)
        XCTAssertEqual(window("2020-01-01", "2026-12-24T12:00")?.1, local(2026, 12, 24, 12))
        if case .failure(let problem) = PhoneTools.photoWindow(from: "2026-12-25", to: "2026-12-24", now: now, timeZone: zone) {
            XCTAssertEqual(problem, .backwards)
        } else {
            XCTFail("a backwards window is refused")
        }
    }

    func testContactQueries() {
        XCTAssertEqual(PhoneTools.contactQuery("sam@example.com"), .email)
        XCTAssertEqual(PhoneTools.contactQuery("+61 400 123 456"), .phone)
        XCTAssertEqual(PhoneTools.contactQuery("(02) 9876-5432"), .phone)
        XCTAssertEqual(PhoneTools.contactQuery("Sam Lee"), .name)
        XCTAssertEqual(PhoneTools.contactQuery("Mum"), .name)
        XCTAssertEqual(PhoneTools.contactQuery("Room 1234"), .name)
        XCTAssertEqual(PhoneTools.contactQuery("123"), .name)
    }

    func testArgumentsAsTheModelSendsThem() {
        let args = PhoneArgs(["title": AnyCodable("  Dentist  "), "limit": AnyCodable(500), "wait": AnyCodable(2.6),
                              "all_day": AnyCodable(true), "done": AnyCodable("no"), "empty": AnyCodable(" "), "count": AnyCodable("7")])
        XCTAssertEqual(args.text("title"), "Dentist")
        XCTAssertNil(args.text("empty"))
        XCTAssertNil(args.text("missing"))
        XCTAssertEqual(args.int("limit", default: 30, range: 1...100), 100)
        XCTAssertEqual(args.int("wait", default: 1, range: 1...10), 3)
        XCTAssertEqual(args.int("count", default: 1, range: 1...10), 7)
        XCTAssertEqual(args.int("missing", default: 30, range: 1...100), 30)
        XCTAssertEqual(args.flag("all_day"), true)
        XCTAssertEqual(args.flag("done"), false)
        XCTAssertNil(args.flag("title"))
        XCTAssertEqual(args.number("wait"), 2.6)
    }

    func testRemindersSortOpenFirstThenByDue() {
        func reminder(_ title: String, due: Date?, done: Bool = false) -> PhoneReminder {
            PhoneReminder(id: title, title: title, list: "Home", due: due, dueHasTime: true, completed: done, completedAt: nil, notes: nil)
        }
        let sorted = PhoneTools.sortReminders([
            reminder("done", due: local(2026, 12, 1), done: true),
            reminder("no due b", due: nil),
            reminder("later", due: local(2026, 12, 30)),
            reminder("no due a", due: nil),
            reminder("sooner", due: local(2026, 12, 25)),
        ]).map(\.title)
        XCTAssertEqual(sorted, ["sooner", "later", "no due a", "no due b", "done"])
        let line = PhoneReminder(id: "R1", title: "Buy milk", list: "Shopping", due: nil, dueHasTime: false, completed: false, completedAt: nil, notes: "2 L\nfull cream").line
        XCTAssertEqual(line, "- [ ] Buy milk [list Shopping; id R1]\n  notes: 2 L full cream")
    }

    func testTheToolListIsCompleteAndWellFormed() throws {
        let names = PhoneTools.names
        XCTAssertEqual(names, ["calendar_events", "calendar_add_event", "calendar_delete_event", "reminders_list", "reminders_add",
                               "reminders_complete", "contacts_search", "phone_location", "photos_find"])
        XCTAssertEqual(Set(names).count, names.count)
        for spec in PhoneTools.specs {
            XCTAssertTrue(JSONSerialization.isValidJSONObject(spec.schema), spec.name)
            XCTAssertEqual(spec.schema["type"] as? String, "object", spec.name)
            let properties = try XCTUnwrap(spec.schema["properties"] as? [String: Any], spec.name)
            let required = try XCTUnwrap(spec.schema["required"] as? [String], spec.name)
            XCTAssertTrue(Set(required).isSubset(of: Set(properties.keys)), spec.name)
            XCTAssertLessThanOrEqual(spec.name.count, 64)
            XCTAssertFalse(spec.description.isEmpty)
        }
        let deny: ConnectorTools.Clearance = { _, _, _ in false }
        let tools = PhoneTools.tools(clear: deny)
        XCTAssertEqual(tools.map(\.name), names)
        for name in names { XCTAssertFalse(ScreenControl.screenTools.contains(name), name) }
        XCTAssertTrue(PhoneTools.instructions.contains("without opening an app or touching the screen"))
        for name in ["calendar_events", "reminders_add", "contacts_search", "phone_location", "photos_find"] {
            XCTAssertTrue(PhoneTools.instructions.contains(name), name)
        }
    }

    func testScreenControlOffStillKeepsThePhoneToolsAndNamesThem() {
        let saved = UserDefaults.standard.object(forKey: ScreenControl.key)
        defer { if let saved { UserDefaults.standard.set(saved, forKey: ScreenControl.key) } else { UserDefaults.standard.removeObject(forKey: ScreenControl.key) } }
        ScreenControl.set(false)
        for name in PhoneTools.names { XCTAssertTrue(ScreenControl.keeps(name), name) }
        XCTAssertTrue(ScreenControl.note.contains("calendar_events"))
        XCTAssertTrue(ScreenControl.refusal.contains("phone tools"))
    }

    func testAnUnknownToolAndTheNotAllowedWords() async {
        let deny: ConnectorTools.Clearance = { _, _, _ in false }
        let answer = await PhoneTools.run("format_disk", PhoneArgs(), clear: deny)
        XCTAssertEqual(answer.isError, true)
        let words = PhoneAccess.notAllowed(.calendar)
        XCTAssertTrue(words.contains("Settings › Phone Access"))
        XCTAssertTrue(words.contains("Nothing was read or changed"))
    }

    func testMissingRequiredArgumentsAreRefusedBeforeAnythingIsAsked() async {
        let asked = AskCounter()
        let count: ConnectorTools.Clearance = { _, _, _ in asked.count += 1; return true }
        let noTitle = await PhoneTools.run("calendar_add_event", PhoneArgs(strings: ["start": "2026-12-25T10:00"]), clear: count)
        XCTAssertEqual(noTitle.isError, true)
        let badStart = await PhoneTools.run("calendar_add_event", PhoneArgs(strings: ["title": "x", "start": "whenever"]), clear: count)
        XCTAssertEqual(badStart.isError, true)
        let backwards = await PhoneTools.run("calendar_add_event", PhoneArgs(strings: ["title": "x", "start": "2026-12-25T10:00", "end": "2026-12-25T09:00"]), clear: count)
        XCTAssertEqual(backwards.isError, true)
        let noReminder = await PhoneTools.run("reminders_add", PhoneArgs(), clear: count)
        XCTAssertEqual(noReminder.isError, true)
        let noQuery = await PhoneTools.run("contacts_search", PhoneArgs(), clear: count)
        XCTAssertEqual(noQuery.isError, true)
        let noID = await PhoneTools.run("reminders_complete", PhoneArgs(), clear: count)
        XCTAssertEqual(noID.isError, true)
        XCTAssertEqual(asked.count, 0, "nothing reaches the owner's approval before the arguments are sound")
    }
}

@MainActor
private final class AskCounter {
    var count = 0
}
