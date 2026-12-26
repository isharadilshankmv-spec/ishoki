import SwiftUI

// Ishoki's home page: one big Talk button (the owner, Dec 26 2026, asked how the home page should look:
// "Minimal, one big Talk button"). The page before your first message is the button, a word for what a
// talk is doing and one line under it; Ishoki's picture and name stay in the top bar as they are in a
// conversation, and the message field stays at the bottom for typing. The suggestions and the greeting
// of the page before are not drawn. A tap starts a talk; while one is on the button shows it (the bars
// of the talk's own mark) and a tap ends it. The page stays until the talk has its first words, then the
// conversation takes over as it did.

/// Whether the home page is the Talk button. One switch, read where the pages are put together.
enum TalkHome {
    static let on = true
}

/// What the home page's Talk button draws and does.
struct TalkHomeInput {
    /// The talk on now; nil while none is.
    var state: TalkState?
    /// What the talk last heard or is doing, for the line under the word.
    var caption: String?
    var start: () -> Void
    var end: () -> Void
}

/// The big Talk button with its word and line. It draws a `TalkState` and nothing else, so each state
/// can be put on screen by itself.
struct TalkHomeButton: View {
    var input: TalkHomeInput
    /// The keyboard is up: the button makes room for the message being written.
    var compact = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The talk as the button shows it: one that ended by itself is said by the message field's notice,
    /// and the button is ready for the next.
    private var talk: TalkState? { input.state.flatMap { $0.isFailed ? nil : $0 } }

    var body: some View {
        let side: CGFloat = compact ? 96 : 176
        VStack(spacing: compact ? 10 : 20) {
            Button {
                if talk == nil { input.start() } else { input.end() }
            } label: {
                ZStack {
                    Circle().fill(Tint.blue.opacity(talk == nil ? 0.07 : 0.14))
                        .frame(width: side * 1.26, height: side * 1.26)
                        .scaleEffect(talk == nil ? 0.94 : 1)
                    Circle().fill(Tint.blue)
                        .frame(width: side, height: side)
                        .shadow(color: Tint.blueShadow, radius: 18, y: 10)
                    mark(side: side)
                }
                .frame(width: side * 1.26, height: side * 1.26)
                .contentShape(.circle)
            }
            .buttonStyle(TalkHomePress())
            .accessibilityLabel(Text(verbatim: talk == nil ? "Talk with Ishoki" : "End Talk"))
            .accessibilityIdentifier("home.talk")
            VStack(spacing: 4) {
                Text(verbatim: word)
                    .font(.allo(.title3, .semibold)).foregroundStyle(Color(.label))
                    .contentTransition(.interpolate)
                    .accessibilityIdentifier("home.talk.word")
                Text(verbatim: line)
                    .font(.allo(.footnote)).foregroundStyle(Color(.secondaryLabel))
                    .lineLimit(2).truncationMode(.head)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("home.talk.line")
            }
            .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity)
        .animation(reduceMotion ? nil : TalkMotion.state, value: input.state)
        .animation(reduceMotion ? nil : HomeMotion.lift, value: compact)
        // A tap you feel as the talk starts and as it ends.
        .sensoryFeedback(.impact(weight: .medium), trigger: talk == nil)
    }

    /// What stands in the button: the waveform of the message field's own Talk button while no talk is
    /// on, then the talk's mark as `TalkOrb` draws it.
    @ViewBuilder private func mark(side: CGFloat) -> some View {
        switch talk {
        case nil:
            Image(systemName: "waveform")
                .font(.system(size: side * 0.36, weight: .semibold)).foregroundStyle(.white)
                .transition(.scale(scale: 0.5).combined(with: .opacity))
        case .acting?:
            Image(systemName: "iphone")
                .font(.system(size: side * 0.34, weight: .semibold)).foregroundStyle(.white)
                .symbolEffect(.pulse, options: .repeating)
                .transition(.scale(scale: 0.5).combined(with: .opacity))
        case let talk?:
            TalkBars(mode: Self.bars(talk), barColor: .white, barSpacingFactor: 0.09, barMinOpacity: 0.4, loudness: talk == .hearing ? 0.7 : 1)
                .frame(width: side * 0.46, height: side * 0.38)
                .transition(.scale(scale: 0.5).combined(with: .opacity))
        }
    }

    static func bars(_ state: TalkState) -> TalkBars.Mode {
        switch state {
        case .connecting: .initializing
        case .listening: .listening
        case .thinking, .acting: .thinking
        case .hearing, .speaking: .speaking
        case .interrupted, .failed: .quiet
        }
    }

    private var word: String { Self.word(talk) }
    private var line: String { Self.line(talk, caption: input.caption) }

    /// The word under the button: what a tap does while no talk is on, then the talk's own word.
    static func word(_ talk: TalkState?) -> String {
        talk?.word ?? "Tap to talk"
    }

    /// The line under the word: what to say while no talk is on, then what the talk last heard or is
    /// doing, or how to end it.
    static func line(_ talk: TalkState?, caption: String?) -> String {
        guard talk != nil else { return "Say what you want done on this iPhone" }
        let said = caption?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return said.isEmpty ? "Tap to end" : said
    }
}

/// The button gives a little under the finger.
private struct TalkHomePress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}
