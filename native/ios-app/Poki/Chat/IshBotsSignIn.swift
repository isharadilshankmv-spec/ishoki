import SwiftUI

/// Signing in to Ish Bots (`IshBotsAccount`): the server and device key the Ish Bots app uses, and the
/// owner's Ish Bots email and password. On success every model Ish Bots offers is ticked and the chat
/// uses the first preferred one; the sheet closes.
struct IshBotsSignIn: View {
    @Environment(\.dismiss) private var dismiss
    var onDone: () -> Void = {}
    @State private var server = IshBotsAccount.saved()?.server ?? ""
    @State private var deviceKey = ""
    @State private var email = IshBotsAccount.saved()?.email ?? ""
    @State private var password = ""
    @State private var working = false
    @State private var problem: String?
    @State private var signing: Task<Void, Never>?

    private var keySaved: Bool { IshBotsAccount.hasDeviceKey(for: server) }

    private var ready: Bool {
        IshBotsAccount.server(from: server) != nil
            && !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty
            && (!deviceKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || keySaved)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://…ts.net:10000", text: $server)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("ishbots.server")
                    SecureField(keySaved ? "Device key (saved)" : "Device key", text: $deviceKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("ishbots.deviceKey")
                } header: {
                    Group {
                        Text("Ish Bots Server")
                    }
                    .settingsHeader()
                } footer: {
                    Group {
                        Text("The address and the X-Device-Access-Key the Ish Bots app uses for its backup address (the Funnel one, ending in :10000). It works with Tailscale off, so Ishoki can still work this iPhone.")
                    }
                    .settingsFooter()
                }
                Section {
                    TextField("Email", text: $email)
                        .keyboardType(.emailAddress)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("ishbots.email")
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .accessibilityIdentifier("ishbots.password")
                } header: {
                    Group {
                        Text("Your Ish Bots Account")
                    }
                    .settingsHeader()
                } footer: {
                    Group {
                        Text("Ishoki keeps only the session, in this iPhone’s Keychain, never the password. The models run on Ish Bots’ own accounts; no model key comes to this iPhone.")
                    }
                    .settingsFooter()
                }
                Section {
                    Button(action: signIn) {
                        HStack {
                            Text(working ? "Signing In…" : "Sign In")
                            Spacer()
                            if working { ProgressView() }
                        }
                    }
                    .disabled(working || !ready)
                    .accessibilityIdentifier("ishbots.signIn")
                } footer: {
                    Group {
                        if let problem {
                            Text(verbatim: problem).foregroundStyle(Color(.systemRed))
                        }
                    }
                    .settingsFooter()
                }
            }
            .navigationTitle(Text(verbatim: IshBotsAccount.providerName))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        signing?.cancel()
                        dismiss()
                    }
                }
            }
            .onDisappear {
                signing?.cancel()
                signing = nil
            }
        }
    }

    private func signIn() {
        working = true
        problem = nil
        let address = server
        let key = deviceKey
        let account = email
        let secret = password
        signing = Task { @MainActor in
            do {
                try await IshBotsAccount.signIn(server: address, deviceKey: key, email: account, password: secret)
                working = false
                password = ""
                onDone()
                dismiss()
            } catch is CancellationError {
                working = false
            } catch {
                working = false
                problem = error.localizedDescription
            }
        }
    }
}

/// The Ish Bots account on its provider's page: who is signed in, Sign In Again and Sign Out.
struct IshBotsAccountSection: View {
    @Environment(\.dismiss) private var dismiss
    var account: IshBotsAccount.Saved
    @State private var signingIn = false

    var body: some View {
        Section {
            LabeledContent("Account", value: account.email)
            LabeledContent("Server", value: account.server)
            Button("Sign In Again") { signingIn = true }
                .accessibilityIdentifier("ishbots.signInAgain")
                .sheet(isPresented: $signingIn) { IshBotsSignIn().outsideStartFlow() }
            Button("Sign Out", role: .destructive) {
                IshBotsAccount.signOut()
                dismiss()
            }
            .accessibilityIdentifier("ishbots.signOut")
        } header: {
            Text(verbatim: IshBotsAccount.providerName).settingsHeader()
        } footer: {
            Text("Every model Ish Bots can run for you, on its own accounts, through your Ish Bots server. A sign-in lasts a week after Ishoki last used it; when Ish Bots asks, sign in again.").settingsFooter()
        }
    }
}
