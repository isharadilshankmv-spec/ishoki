#if DEBUG
import SwiftUI

/// Test-owned stores and a held model result; clearing uses the normal Settings flow.
@MainActor
enum SensesHomeUITestFixture {
    nonisolated static var active: Bool { ProcessInfo.processInfo.arguments.contains("-pokiUITestSensesHome") }
    nonisolated static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("senses-home-" + UUID().uuidString)
    static let defaults: UserDefaults = {
        let suite = "senses-home-" + UUID().uuidString
        return UserDefaults(suiteName: suite)!
    }()
    static var pending: CheckedContinuation<[HomeShortcut], Never>?
    static var requests = 0
    static func suggestions() -> SensesSuggestions {
        SensesSuggestions(enabled: { true }, produce: {
            requests += 1
            if requests == 1 { return await withCheckedContinuation { pending = $0 } }
            // Only this fixture's preferences are changed, so example pills cannot hide the result.
            for existing in HomeShortcutStore.shared.shortcuts { HomeShortcutStore.shared.forget(existing) }
            return [pill("Fresh suggestion")]
        })
    }
    static func pill(_ text: String) -> HomeShortcut {
        HomeShortcut(key: text, app: "com.apple.mobilenotes", appName: "Notes", text: text, prompt: text)
    }
    static func lock() -> HistoryLock {
        HistoryLock(boundary: .init(biometrics: { .init(ready: true, name: "Face ID", blockedOrDeniedOnHardware: false) },
                                   passcodeSet: { true }, evaluate: { _, _ in true }, forgetPIN: {}, defaults: defaults))
    }
}

struct SensesHomeUITestControls: View {
    @State private var released = false
    var body: some View {
        Button(released ? "Old result released" : "Release old result") {
            SensesHomeUITestFixture.pending?.resume(returning: [SensesHomeUITestFixture.pill("Old suggestion")])
            SensesHomeUITestFixture.pending = nil
            released = true
        }.accessibilityIdentifier("fixture.history.release").font(.caption)
    }
}
#endif
