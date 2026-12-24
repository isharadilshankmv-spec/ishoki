import Foundation

/// Act, don't announce. The owner (Dec 24 2026): "it's like oh yeah right I'm doing this but it's never
/// doing it, that's not what I need", "I just need to do things as I say". pi's loop ends on an answer
/// without a tool call, so an answer that only promises ("I'll check that now", "One moment") ends the
/// task with nothing done, and Voice reads that promise aloud as the answer. Every task is told not to
/// do that, and PiLoop.run asks the model to do the work now when it still does (at most `maxNudges`
/// times a task). Each task also gets the date and time, so nothing needs the screen to learn them.
enum ActNow {
    /// Added to every task's instructions.
    static let instructions = "Act, don't announce. Never answer that you will do, are doing or are checking something unless that same reply calls the tool that does it: an answer without a tool call ends the task, so a promise does nothing. Do every step with your tools until the task is finished, then answer with the result. If something can't be done with your tools, say so plainly instead."

    /// Sent to the model after an answer that only promised.
    static let nudge = "You said you would do it, but you called no tool, so nothing has been done yet. Do it now: call the tools the task needs and keep going until it is finished, then answer with the result in one or two sentences. If it can't be done with the tools you have, say plainly what you couldn't do and why. Do not say that you are doing it."

    static let maxNudges = 2

    /// Words that say the work is still to come.
    private static let promises = [
        " i'll ", " i will ", " let me ", " i'm going to ", " i am going to ", " i'm checking", " i am checking",
        " i'm looking", " i am looking", " i'm searching", " i am searching", " i'm working on", " i am working on",
        " i'm getting", " i'm pulling", " i'm asking", " i'm sending", " i'm opening", " i'm finding", " i'm on it",
        " on it.", " on it!", " on it,", " checking now", " checking that", " checking on ", " checking your", " checking for",
        " looking into", " looking that up", " looking it up", " one moment", " one sec", " just a moment", " just a sec",
        " give me a moment", " give me a sec", " give me a minute", " hang on", " hold on", " stand by", " bear with me",
        " right away", " working on it", " on my way", " will do", " this may take", " this might take", " it may take",
        " it might take", " this will take", " it'll take", " let's see", " let's check", " let's find", " let's look",
    ]

    /// Words that make the answer a real stop: it can't be done, it asks or offers, it waits for the
    /// owner, or something was done or handed on.
    private static let stops = [
        " can't", " cannot", " couldn't", " could not", " unable", " not able", " isn't possible", " not possible",
        " no way to", " don't have access", " do not have access", " need you", " need your", " needs you", " needs your",
        " if you ", " if you'd", " would you like", " do you want", " want me to", " shall i", " should i", " let me know",
        " happy to", " feel free", " all done", " it's done", " that's done", " done.", " done!", " done,", " i've ",
        " i have ", " finished", " completed", " here's", " here is", " here are", " sent ", " sent.", " added",
        " created", " found ", " booked", " turned off", " turned on", " approve", " approval", " permission",
        " allow ", " sign in", " signed out", " log in", " is waiting", " waiting for you", " in the background",
        " let you know", " get back to you", " i'll tell you", " i'll report", " i'll update you", " handed", " asked ",
    ]

    /// True when the answer only says the work is coming: short, no question, nothing done, no reason it
    /// can't be done.
    static func onlyPromises(_ text: String) -> Bool {
        let flat = text.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !flat.isEmpty, flat.count <= 280 else { return false }
        if flat.hasSuffix("?") || flat.hasSuffix("\u{FF1F}") { return false }
        let padded = " " + flat + " "
        if padded.hasPrefix(" done") { return false }
        if stops.contains(where: { padded.contains($0) }) { return false }
        return promises.contains(where: { padded.contains($0) })
    }

    /// The date, time and time zone for a task's instructions.
    static func now(_ date: Date = Date(), zone: TimeZone = .current) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = zone
        format.dateFormat = "EEEE d MMMM yyyy, HH:mm"
        let seconds = zone.secondsFromGMT(for: date)
        let sign = seconds < 0 ? "-" : "+"
        let offset = sign + String(format: "%02d:%02d", abs(seconds) / 3600, (abs(seconds) % 3600) / 60)
        return "Now on this iPhone: \(format.string(from: date)) (time zone \(zone.identifier), UTC\(offset)). Use it for today, tomorrow and any time asked; never look at the screen for the date or time."
    }
}
