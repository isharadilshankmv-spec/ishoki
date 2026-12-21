import SwiftUI
import UIKit

/// Settings › Web Control: sign this iPhone in to the owner's relay account, or out again.
struct WebControlView: View {
    @State private var control = WebControl.shared
    @State private var url = ""
    @State private var username = ""
    @State private var password = ""
    @State private var deviceName = UIDevice.current.name
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Form {
            if let saved = control.saved {
                Section {
                    LabeledContent("Account", value: saved.account)
                    LabeledContent("This iPhone", value: saved.deviceName)
                    LabeledContent("Relay", value: URL(string: saved.url)?.host() ?? saved.url)
                    LabeledContent("Status", value: statusText)
                } footer: {
                    Text("Tasks sent to this iPhone from the relay's web page run with the model chosen in Poki's settings. Keep Poki open, or its background mode on, so it can pick them up.")
                }
                if let last = control.lastResult {
                    Section("Last Result") { Text(last).font(.footnote) }
                }
                Section {
                    Button("Sign Out", role: .destructive) {
                        Task { await control.signOut() }
                    }
                }
            } else {
                Section {
                    TextField("https://relay.example.com", text: $url)
                        .keyboardType(.URL).textContentType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Username", text: $username)
                        .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Password", text: $password).textContentType(.password)
                    TextField("Name for this iPhone", text: $deviceName)
                } header: {
                    Text("Your Account")
                } footer: {
                    if let error { Text(error).foregroundStyle(.red) } else if case .problem(let why) = control.state { Text(why).foregroundStyle(.red) } else {
                        Text("Sign in with the account on your Agent Controller relay. This iPhone then shows up on its web page next to your computers.")
                    }
                }
                Section {
                    Button {
                        Task { await signIn() }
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

    private func signIn() async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            try await control.signIn(url: url, username: username, password: password, deviceName: deviceName)
            password = ""
        } catch {
            self.error = error.localizedDescription
        }
    }
}
