import Foundation
import PokiCore

/// One step Fast Voice really carried out on the phone, for what it says afterwards.
struct FastVoiceStep: Equatable, Sendable {
    enum Kind: String, Equatable, Sendable {
        case launch, settings, tap, type, key, scroll, back, home, wait, other
    }

    let kind: Kind
    /// The app's name for a launch, the button's safe label for a tap (never typed text); nil otherwise.
    var name: String?

    init(_ kind: Kind, name: String? = nil) {
        self.kind = kind
        self.name = name
    }
}

/// What the request now running, or the last one, did on the phone.
struct FastVoiceRunReport: Equatable, Sendable {
    var steps: [FastVoiceStep] = []
    /// The planner's own words when it ended with `done "…"`.
    var summary: String?
    /// The request touched something private (FastVoiceDiagnosticSanitizer): no labels or summary aloud.
    var sensitive = false

    static let maxSteps = 24

    mutating func add(_ step: FastVoiceStep) {
        steps.append(step)
        if steps.count > Self.maxSteps { steps.removeFirst(steps.count - Self.maxSteps) }
    }

    /// The steps as they may be said aloud: for a private request, only which apps were opened.
    var speakableSteps: [FastVoiceStep] {
        guard sensitive else { return steps }
        return steps.map { FastVoiceStep($0.kind, name: $0.kind == .launch ? $0.name : nil) }
    }
}

/// What Fast Voice says when a request ends: what it did, in one short sentence, or why it could not,
/// never only "Done" (the owner, Dec 25 2026: "instead of done, say what happened").
enum FastVoiceSpokenResult {
    /// The words to say, or nil when the talk ends without a result (an approval, a decline, a stop).
    static func sentence(for outcome: FastVoiceRunOutcome, report: FastVoiceRunReport) -> String? {
        let did = didPhrase(report.speakableSteps)
        switch outcome {
        case .completed:
            if let did { return finish(did) }
            if !report.sensitive, let summary = cleanSummary(report.summary) { return summary }
            return AppLocalization.text(LocalizedStringResource("I didn't need to change anything."))
        case .dispatched:
            guard let did else {
                return AppLocalization.text(LocalizedStringResource("I sent it, but couldn't check that it worked."))
            }
            return capitalizedFirst(AppLocalization.text(LocalizedStringResource("\(did), but I couldn't check that it worked.")))
        case .failed(let reason):
            let why = VoiceHandsFree.spokenReason(reason)
            guard let did else { return why }
            return finish(did) + " " + why
        case .needsOwnerApproval, .declined, .cancelled:
            return nil
        }
    }

    // MARK: - Steps

    /// The step for an action line Fast Voice ran. `recordedAction` is the line as kept for the next
    /// round, with a tapped button's safe label (`tap 12 ("Send")`, FastVoiceDiagnosticSanitizer).
    static func step(kind: String, action: JSON, recordedAction: String = "") -> FastVoiceStep {
        switch kind {
        case "launch":
            let bundle = action["launch"].flatMap { $0["bundle"]?.string ?? $0.string }
            return FastVoiceStep(.launch, name: bundle.map(appName))
        case "tap": return FastVoiceStep(.tap, name: tappedLabel(recordedAction))
        case "type": return FastVoiceStep(.type)
        case "key": return FastVoiceStep(.key)
        case "button": return FastVoiceStep(action["button"]?.string == "home" ? .home : .other)
        case "swipe", "scroll", "scroll_to": return FastVoiceStep(.scroll)
        case "back": return FastVoiceStep(.back)
        case "wait": return FastVoiceStep(.wait)
        default: return FastVoiceStep(.other)
        }
    }

    /// The label FastVoiceDiagnosticSanitizer added to a tap: `tap 12 ("Send")` → `Send`. A label with
    /// no letters (a digit, a symbol) is not said: keypads stay unspoken.
    static func tappedLabel(_ recordedAction: String) -> String? {
        guard recordedAction.hasSuffix("\")"),
              let open = recordedAction.range(of: " (\"", options: .backwards),
              open.upperBound <= recordedAction.index(recordedAction.endIndex, offsetBy: -2) else { return nil }
        let label = recordedAction[open.upperBound..<recordedAction.index(recordedAction.endIndex, offsetBy: -2)]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, label.count <= 36, label.rangeOfCharacter(from: .letters) != nil else { return nil }
        return label
    }

    /// An app's name as the iPhone shows it, or the last part of its bundle ID.
    static func appName(_ bundleID: String) -> String {
        if let app = KnownApps.find(bundleID) { return app.name(in: .current) }
        if let installed = DynamicApps.name(forID: bundleID)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !installed.isEmpty {
            return installed
        }
        let last = bundleID.split(separator: ".").last.map(String.init) ?? bundleID
        return last.prefix(1).uppercased() + last.dropFirst()
    }

    /// "opened YouTube and tapped “Search”": at most three parts, the first and the last two.
    static func didPhrase(_ steps: [FastVoiceStep]) -> String? {
        var parts: [String] = []
        var index = 0
        let shown = steps.filter { $0.kind != .wait && $0.kind != .other }
        while index < shown.count {
            let step = shown[index]
            var run = 1
            while index + run < shown.count, shown[index + run].kind == step.kind,
                  step.kind != .launch || shown[index + run].name == step.name {
                run += 1
            }
            if step.kind == .tap, run >= 3 {
                parts.append(AppLocalization.text(LocalizedStringResource("tapped \(run) buttons")))
            } else if step.kind == .tap {
                for tap in shown[index..<(index + run)] { parts.append(phrase(tap)) }
            } else {
                parts.append(phrase(step))
            }
            index += run
        }
        var deduplicated: [String] = []
        for part in parts where !part.isEmpty && deduplicated.last != part { deduplicated.append(part) }
        if deduplicated.count > 3 { deduplicated = [deduplicated[0]] + deduplicated.suffix(2) }
        guard !deduplicated.isEmpty else { return nil }
        let formatter = ListFormatter()
        formatter.locale = AppLocalization.locale
        return formatter.string(from: deduplicated) ?? deduplicated.joined(separator: ", ")
    }

    private static func phrase(_ step: FastVoiceStep) -> String {
        switch step.kind {
        case .launch:
            if let name = step.name { return AppLocalization.text(LocalizedStringResource("opened \(name)")) }
            return AppLocalization.text(LocalizedStringResource("opened the app"))
        case .settings:
            return AppLocalization.text(LocalizedStringResource("opened Settings"))
        case .tap:
            if let name = step.name { return AppLocalization.text(LocalizedStringResource("tapped “\(name)”")) }
            return AppLocalization.text(LocalizedStringResource("tapped a button"))
        case .type:
            return AppLocalization.text(LocalizedStringResource("typed the text"))
        case .key:
            return AppLocalization.text(LocalizedStringResource("pressed a key"))
        case .scroll:
            return AppLocalization.text(LocalizedStringResource("scrolled"))
        case .back:
            return AppLocalization.text(LocalizedStringResource("went back"))
        case .home:
            return AppLocalization.text(LocalizedStringResource("went to the Home Screen"))
        case .wait, .other:
            return ""
        }
    }

    // MARK: - Sentences

    /// The planner's `done "…"` words when they make one short plain sentence.
    static func cleanSummary(_ summary: String?) -> String? {
        guard let summary else { return nil }
        let flat = summary.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard flat.count >= 3, flat.count <= 140, flat.rangeOfCharacter(from: .letters) != nil else { return nil }
        if let last = flat.last, ".!?。！？".contains(last) { return capitalizedFirst(flat) }
        return finish(flat)
    }

    private static var isChinese: Bool { AppLocalization.language.hasPrefix("zh") }

    /// A phrase as a sentence: a capital first letter and a full stop.
    static func finish(_ phrase: String) -> String {
        capitalizedFirst(phrase) + (isChinese ? "。" : ".")
    }

    static func capitalizedFirst(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }
}
