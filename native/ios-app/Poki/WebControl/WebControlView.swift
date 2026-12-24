import SwiftUI
import UIKit

/// Settings › Web Control: sign this iPhone in to the owner's relay account, or out again.
struct WebControlView: View {
    @Environment(AppModel.self) private var model
    @State private var control = WebControl.shared
    @State private var url = ""
    @State private var username = ""
    @State private var password = ""
    @State private var deviceName = UIDevice.current.name
    @State private var busy = false
    @State private var error: String?
    /// The relay's own certificate, waiting for the owner to compare its code with the web page.
    @State private var pendingTrust: WebControl.NeedsTrust?

    var body: some View {
        Form {
            if let saved = control.saved {
                Section {
                    LabeledContent("Account", value: saved.account)
                    LabeledContent("This iPhone", value: saved.deviceName)
                    LabeledContent("Relay", value: URL(string: saved.url)?.host() ?? saved.url)
                    if let pin = saved.pin {
                        LabeledContent("Certificate", value: PinCheck.code(pin))
                    }
                    LabeledContent("Status", value: statusText)
                } footer: {
                    Text("Tasks sent to this iPhone from the relay’s web page run with the model chosen in Ishoki’s settings. While you are signed in here, Ishoki keeps running in the background to pick them up, also with the iPhone locked. Don’t swipe Ishoki away in the app switcher.")
                }
                // A Web Control task unlocks a locked iPhone only with Unlock for Agents on (AppModel's
                // unlockForLocalTask); the setting is a page away, so it is linked here.
                if model.supportsAutoUnlock {
                    Section {
                        NavigationLink {
                            AutoUnlockSettingsView().settingsPage()
                        } label: {
                            LabeledContent("Unlock for Agents", value: model.autoUnlock.forAgents ? AppLocalization.text("On") : AppLocalization.text("Off"))
                        }
                    } footer: {
                        Text("Web Control tasks unlock a locked iPhone only when Unlock for Agents is on.")
                    }
                }
                if let last = control.lastResult {
                    Section("Last Result") { Text(last).font(.footnote) }
                }
                Section {
                    Button("Sign Out", role: .destructive) {
                        Task { await control.signOut() }
                    }
                }
            } else if let trust = pendingTrust {
                Section {
                    Text(trust.code)
                        .font(.title2.monospaced().weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    Button {
                        Task { await signIn(trusting: trust.fingerprint) }
                    } label: {
                        if busy { ProgressView() } else { Text("The Codes Match") }
                    }
                    .disabled(busy)
                    Button("Cancel", role: .cancel) { pendingTrust = nil }
                } header: {
                    Text("Check This Code")
                } footer: {
                    if let error { Text(error).foregroundStyle(.red) } else {
                        Text("This relay uses its own certificate. Make sure the code above matches the one on the relay’s web page under Add an iPhone. If it doesn’t match, don’t continue: something else may be answering on this network.")
                    }
                }
            } else {
                Section {
                    TextField("https://your-mac.your-tailnet.ts.net:8788", text: $url)
                        .keyboardType(.URL).textContentType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Username", text: $username)
                        .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Password", text: $password).textContentType(.password)
                    TextField("Name for this iPhone", text: $deviceName)
                } header: {
                    Text("Your Account")
                } footer: {
                    if let error { Text(error).foregroundStyle(.red) } else if case .problem(let why) = control.state { Text(why).foregroundStyle(.red) } else {
                        Text("Sign in with the account on your Agent Controller relay. Use the Mac's Tailscale address with port 8788 (it works with Tailscale on, at home or away), or the home address shown on its web page under Add an iPhone.")
                    }
                }
                Section {
                    Button {
                        Task { await signIn(trusting: nil) }
                    } label: {
                        if busy { ProgressView() } else { Text("Sign In") }
                    }
                    .disabled(busy || url.isEmpty || username.isEmpty || password.isEmpty)
                }
            }
        }
        .navigationTitle("Web Control")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var statusText: String {
        switch control.state {
        case .signedOut: "Signed out"
        case .connecting: "Connecting…"
        case .waiting: "Waiting for tasks"
        case .working: "Working on a task"
        case .problem(let why): why
        }
    }

    private func signIn(trusting pin: String?) async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            try await control.signIn(url: url, username: username, password: password, deviceName: deviceName, trusting: pin)
            password = ""
            pendingTrust = nil
        } catch let needs as WebControl.NeedsTrust {
            pendingTrust = needs
        } catch {
            self.error = error.localizedDescription
            if pin != nil { pendingTrust = nil }
        }
    }
}
