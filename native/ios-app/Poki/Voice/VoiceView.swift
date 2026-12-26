import AVFoundation
import SwiftUI

struct VoiceView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    var close: (() -> Void)?
    var embedded = false
    @State private var fastVoiceEnabled = FastVoiceSettings.isEnabled
    @AppStorage(FieldDictation.buttonKey) private var dictationButton = FieldDictation.buttonShown
    @State private var modelVersion = ModelKeys.saved
    @State private var pickingModel: ModelUse?
    @State private var handsFree = VoiceHandsFree.isOn()
    @State private var overMusic = VoiceHandsFree.listensOverMusic()
    @State private var fastSpeaks = VoiceHandsFree.fastVoiceSpeaks()
    @State private var needsName = VoiceHandsFree.needsNameOverOtherAudio()
    @State private var microphoneMode = VoiceHandsFree.microphoneModeName

    private var voice: VoiceModel { app.voice }

    var body: some View {
        if embedded {
            form
        } else {
            NavigationStack {
                form.settingsPage()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { if let close { close() } else { dismiss() } }
                        }
                    }
            }
        }
    }

    private var form: some View {
        let _ = modelVersion
        return ScrollView {
            VStack(spacing: 18) {
                VStack(spacing: 10) {
                    SettingsChoiceCard(title: AppLocalization.text("Fast Voice"),
                                       detail: AppLocalization.text("Transcribe in real time and act immediately"),
                                       selected: fastVoiceEnabled) { selectMode(fast: true) }
                        .accessibilityIdentifier("voice.mode.fast")
                    SettingsChoiceCard(title: AppLocalization.text("Standard Voice"),
                                       detail: AppLocalization.text("Talk back and forth in real time"),
                                       selected: !fastVoiceEnabled) { selectMode(fast: false) }
                        .accessibilityIdentifier("voice.mode.standard")
                }
                group("Voice Pipeline") {
                    if fastVoiceEnabled {
                        FastVoiceTranscriptionSettingsSection(storage: app.storage)
                        VoiceRowDivider()
                        modelButton(.chat)
                    } else {
                        modelButton(.voice)
                        VoiceRowDivider()
                        speakerRow
                    }
                }
                handsFreeSettings
                talkButtonSettings
                preferences
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 34)
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(AppLocalization.text("Voice Interaction"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            fastVoiceEnabled = FastVoiceSettings.isEnabled(in: app.storage)
            handsFree = VoiceHandsFree.isOn(in: app.storage)
            overMusic = VoiceHandsFree.listensOverMusic(in: app.storage)
            fastSpeaks = VoiceHandsFree.fastVoiceSpeaks(in: app.storage)
            needsName = VoiceHandsFree.needsNameOverOtherAudio(in: app.storage)
            microphoneMode = VoiceHandsFree.microphoneModeName
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            microphoneMode = VoiceHandsFree.microphoneModeName
        }
        .onReceive(NotificationCenter.default.publisher(for: ModelKeys.changed)) { _ in modelVersion = ModelKeys.saved }
        .sheet(item: $pickingModel) { use in
            VoiceModelChoices(use: use, storage: app.storage)
        }
    }

    private func selectMode(fast: Bool) {
        voice.selectMode(fast: fast)
        fastVoiceEnabled = voice.fastVoiceEnabled
    }

    private func group<Rows: View>(_ title: LocalizedStringKey, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.allo(size: 14.5, relativeTo: .subheadline, .bold))
                .foregroundStyle(.secondary).padding(.horizontal, 14).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0, content: rows)
                .font(.allo(.callout))
                .modifier(SettingsCardSurface())
        }
    }

    private func modelButton(_ use: ModelUse) -> some View {
        let execution = use == .chat
        let name = execution ? executionModel : liveModel
        let signIn = !execution && name == nil && ModelAccounts.chatGPTVoiceStatus(storage: app.storage) == .signInAgain
        return Button { pickingModel = use } label: {
            VoiceSettingsRow(title: execution ? Text("Execution Model") : Text("Voice Model"),
                             symbol: execution ? "sparkles" : "waveform", warns: name == nil) {
                HStack(spacing: 7) {
                    if let name {
                        Circle().fill(Tint.green).frame(width: 7, height: 7)
                        Text(verbatim: name)
                    } else if signIn {
                        VoiceWarning(title: "Sign In Again")
                    } else {
                        VoiceWarning(title: "Missing Model")
                    }
                    VoiceChevron()
                }
            }
        }
        .buttonStyle(PressedDimStyle())
        .accessibilityIdentifier(execution ? "voice.executionModel" : "voice.liveModel")
    }

    private var executionModel: String? {
        ModelKeys.hasUsableKey(in: app.storage) ? ModelKeys.selectedShortModelName(in: app.storage) : nil
    }

    private var liveModel: String? {
        if voice.usesChatGPTSubscription {
            return ModelAccounts.chatGPTVoiceStatus(storage: app.storage) == .active ? "ChatGPT" : nil
        }
        if let account = VoiceDirect.account(in: app.storage) {
            let id = ModelCatalog.voiceModelID(for: account, storage: app.storage)
            return ModelCatalog.voiceChoices(for: account, storage: app.storage).first { $0.id == id }?.name ?? id
        }
        if voice.bridge != nil { return AppLocalization.text("Voice bridge") }
        // No voice account: Standard Voice still talks by dictation (the chat's model answers and the
        // iPhone's own voice reads it aloud), so the row says that rather than Missing Model.
        return VoiceDirect.canDictate(in: app.storage) ? AppLocalization.text("On-Device Dictation") : nil
    }

    private var speakerRoute: LiveVoiceRoute? {
        if voice.usesChatGPTSubscription { return .chatgpt }
        guard let account = VoiceDirect.account(in: app.storage) else { return nil }
        return account == .gemini ? .gemini : .realtimeAPI
    }

    private var speakerRow: some View {
        let route = speakerRoute
        return NavigationLink {
            if let route { LiveVoicePickerView(route: route) }
        } label: {
            VoiceSettingsRow(title: Text("Playback Voice"), symbol: "mic") {
                HStack(spacing: 7) {
                    if let route {
                        Text(verbatim: VoiceCatalog.voice(for: route, in: app.storage).displayName)
                        VoiceChevron()
                    } else {
                        Text("Not Available")
                    }
                }
            }
        }
        .buttonStyle(PressedDimStyle())
        .disabled(route == nil)
        .accessibilityIdentifier("voice.speaker")
    }

    /// Talk on the Live Activity while Ishoki stands by (ActivityController.keepsTalkReady).
    private var talkButtonSettings: some View {
        VStack(alignment: .leading, spacing: 7) {
            group("Talk Button") {
                Toggle(isOn: Binding(get: { app.showsTalkReady }, set: { app.setShowsTalkReady($0) })) {
                    SettingsLabel("Talk in Dynamic Island", systemImage: "platter.filled.top.iphone")
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .accessibilityIdentifier("voice.talkButton")
            }
            Text("Ishoki stays in the Dynamic Island and on the Lock Screen while it waits. Touch and hold it, then tap Talk: Ishoki starts listening in the app you are in. iOS takes it away after about 8 hours, and when Ishoki is closed; it comes back when you open Ishoki.")
                .font(.allo(.footnote))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
        }
    }

    /// Hands-free talk and listening over music (VoiceHandsFree). They apply from the next talk.
    private var handsFreeSettings: some View {
        VStack(alignment: .leading, spacing: 7) {
            group("Hands-Free") {
                Toggle(isOn: $handsFree) { SettingsLabel("Hands-Free Talk", systemImage: "ear") }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .onChange(of: handsFree) { _, on in VoiceHandsFree.setOn(on, in: app.storage) }
                    .accessibilityIdentifier("voice.handsFree")
                VoiceRowDivider()
                Toggle(isOn: $overMusic) { SettingsLabel("Listen Over Music", systemImage: "music.note") }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .onChange(of: overMusic) { _, on in VoiceHandsFree.setListensOverMusic(on, in: app.storage) }
                    .accessibilityIdentifier("voice.overMusic")
                VoiceRowDivider()
                Toggle(isOn: $needsName) { SettingsLabel("Ishoki First Over Music", systemImage: "person.wave.2") }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .onChange(of: needsName) { _, on in VoiceHandsFree.setNeedsNameOverOtherAudio(on, in: app.storage) }
                    .accessibilityIdentifier("voice.needsNameOverOtherAudio")
                VoiceRowDivider()
                Toggle(isOn: $fastSpeaks) { SettingsLabel("Fast Voice Speaks Results", systemImage: "speaker.wave.2") }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .onChange(of: fastSpeaks) { _, on in VoiceHandsFree.setFastVoiceSpeaks(on, in: app.storage) }
                    .accessibilityIdentifier("voice.fastVoiceSpeaks")
                VoiceRowDivider()
                Button {
                    // iOS's own Mic Mode picker (Control Center): Voice Isolation keeps only the owner's voice.
                    AVCaptureDevice.showSystemUserInterface(.microphoneModes)
                } label: {
                    VoiceSettingsRow(title: Text("Microphone Mode"), symbol: "mic") {
                        HStack(spacing: 7) {
                            Text(verbatim: microphoneMode)
                            VoiceChevron()
                        }
                    }
                }
                .buttonStyle(PressedDimStyle())
                .accessibilityIdentifier("voice.microphoneMode")
            }
            Text("Hands-free, Ishoki listens by itself: pause and it acts on what you said, then it listens again, until you say goodbye (over music, \u{201C}goodbye Ishoki\u{201D}), stop listening or close the app (only the voice stops). Over music, the music keeps playing, dips while you speak, and your voice is picked out of it; noise and other voices are not taken as requests. With Ishoki First Over Music, only what starts with \u{201C}Ishoki\u{201D} counts while music or a video plays. For the cleanest result choose Voice Isolation in Microphone Mode while Ishoki is listening. Fast Voice taps the screen and says what it did, or why not; with Headless Mode on, Ishoki talks with Standard Voice instead. Siri: \u{201C}Turn on Ishoki\u{201D}, \u{201C}Turn off Ishoki\u{201D}.")
                .font(.allo(.footnote))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
        }
    }

    private var preferences: some View {
        @Bindable var voice = voice
        return group("Input and Shortcuts") {
            Toggle(isOn: $dictationButton) { SettingsLabel("Dictation Button in Message Field", systemImage: "mic.fill") }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .accessibilityIdentifier("voice.dictationButton")
            VoiceRowDivider()
            Toggle(isOn: $voice.muted) { SettingsLabel("Mute Voice Replies", systemImage: "speaker.slash.fill") }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .accessibilityIdentifier("voice.mute")
            #if canImport(ScreenCaptureKit)
            if #available(iOS 27, *) {
                VoiceRowDivider()
                AppAudioSettings(talkIsOn: voice.isOn)
            }
            #endif
            VoiceRowDivider()
            NavigationLink {
                Form { ActionButtonSection() }
                    .navigationTitle(AppLocalization.text(LocalizedStringResource("Action Button", table: "Entry")))
                    .settingsPage()
            } label: {
                VoiceSettingsRow(title: Text("Action Button", tableName: "Entry"), symbol: "button.programmable") {
                    HStack(spacing: 7) {
                        Text("Poki Voice", tableName: "Entry")
                        VoiceChevron()
                    }
                }
            }
            .buttonStyle(PressedDimStyle())
            .accessibilityIdentifier("voice.actionButton")
        }
    }
}

struct VoiceRowDivider: View {
    var body: some View { Divider().padding(.leading, 56) }
}

struct VoiceChevron: View {
    var body: some View {
        Image(systemName: "chevron.forward").font(.system(size: 12, weight: .semibold)).accessibilityHidden(true)
    }
}

struct VoiceWarning: View {
    let title: LocalizedStringKey

    var body: some View {
        Text(title).font(.allo(.caption, .semibold)).foregroundStyle(Tint.amberInk)
            .padding(.horizontal, 10).padding(.vertical, 4).background(Tint.amberSoft, in: .capsule)
    }
}

struct VoiceSettingsRow<Value: View>: View {
    let title: Text
    let symbol: String
    var warns = false
    var neutral = false
    @ViewBuilder var value: Value
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 12) {
            SettingsIcon(symbol: symbol, warns: warns, neutral: neutral)
            TitleValueLayout(inline: !typeSize.isAccessibilitySize, truncatesValue: false) {
                title.foregroundStyle(Color(.label))
                value.font(.allo(.callout)).foregroundStyle(Color(.secondaryLabel))
                title.fixedSize().hidden().accessibilityHidden(true)
            }
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 48)
        .contentShape(.rect)
    }
}

private struct VoiceModelChoices: View {
    let use: ModelUse
    let storage: PokiStorage
    @Environment(\.dismiss) private var dismiss
    @State private var version = ModelKeys.saved

    var body: some View {
        let _ = version
        let selected = ModelPicks.current(use, storage: storage)
        NavigationStack {
            List {
                ForEach(ModelPicks.groups(use, storage: storage)) { group in
                    Section {
                        ForEach(group.items) { item in
                            Button {
                                ModelPicks.pick(item.pick, for: use, storage: storage)
                                dismiss()
                            } label: {
                                HStack {
                                    Text(verbatim: item.name).foregroundStyle(Color(.label))
                                    Spacer()
                                    if selected == item.pick { Image(systemName: "checkmark") }
                                }
                            }
                            .accessibilityAddTraits(selected == item.pick ? .isSelected : [])
                        }
                    } header: { Text(verbatim: group.name) }
                }
                Section {
                    NavigationLink { ModelSettingsView().settingsPage() } label: { Text("Manage Models") }
                }
            }
            .settingsPage()
            .navigationTitle(use == .chat ? AppLocalization.text("Execution Model") : AppLocalization.text("Voice Model"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onReceive(NotificationCenter.default.publisher(for: ModelKeys.changed)) { _ in version = ModelKeys.saved }
        }
        .presentationDetents([.medium, .large])
    }
}

#if canImport(ScreenCaptureKit)
@available(iOS 27, *)
private struct AppAudioSettings: View {
    private let capture = AppAudioCapture.shared
    let talkIsOn: Bool

    var body: some View {
        let sharing = capture.buffer != nil
        Button {
            if sharing { capture.stop() } else { capture.choose() }
        } label: {
            VoiceSettingsRow(title: Text("App Audio"), symbol: "waveform") {
                HStack(spacing: 7) {
                    if sharing { Text("Sharing Audio") } else { Text("Not Sharing") }
                    VoiceChevron()
                }
            }
        }
        .buttonStyle(PressedDimStyle())
        .disabled(!sharing && (capture.isTransitioning || talkIsOn))
        .accessibilityHint(sharing ? Text("Stop Listening to App Audio") : Text("Listen to App Audio"))
        .accessibilityIdentifier(sharing ? "voice.stopAppAudio" : "voice.startAppAudio")
        if capture.didFail {
            Text("App audio capture is unavailable.").foregroundStyle(.orange).settingsFooter().padding(.bottom, 10)
        }
    }
}
#endif

/// Voice's rows on Settings › Advanced: how long the last answer took, and the voice bridge on a Mac
/// (live voice without an OpenAI key on this iPhone). They were Voice's own Advanced.
struct VoiceAdvancedRows: View {
    @Environment(AppModel.self) private var app
    @State private var bridgeText = ""
    @State private var editingBridge = false
    @State private var bridgeRejected = false
    @State private var removingBridge = false

    private var voice: VoiceModel { app.voice }

    var body: some View {
        if let ms = voice.lastTurnMS {
            LabeledContent { Text(verbatim: "\(ms) ms") } label: { SettingsLabel("Last Answer", systemImage: "timer") }
        }
        if let bridge = voice.bridge, !editingBridge {
            LabeledContent { Text(bridge.display).font(.footnote.monospaced()) } label: { SettingsLabel("Mac Voice Bridge", systemImage: "macbook") }
            Button { bridgeText = bridge.base.absoluteString; bridgeRejected = false; editingBridge = true } label: {
                SettingsRow(title: "Change Address", symbol: "pencil")
            }
            // The address carries the bridge's secret and is kept through a reinstall (SettingsVault):
            // removing it here is the only way to take it off the iPhone.
            Button(role: .destructive) { removingBridge = true } label: {
                SettingsRow(title: "Remove Address", symbol: "trash")
            }
            .accessibilityIdentifier("voice.bridge.remove")
            .confirmationDialog("Remove the Mac voice bridge address?", isPresented: $removingBridge, titleVisibility: .visible) {
                Button("Remove Address", role: .destructive) {
                    voice.removeBridge()
                    bridgeText = ""
                    // Now, not a second later: Poki closed in between would get the address back at its next launch.
                    SettingsVault.save()
                }
            } message: {
                Text("Talk with Poki then needs an OpenAI API key, or the address entered again.")
            }
        } else {
            TextField("Mac voice bridge address", text: $bridgeText)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                .font(.body.monospaced())
                .onSubmit(saveBridge)
            Button(action: saveBridge) { SettingsRow(title: "Save Address", symbol: "checkmark") }
                .disabled(bridgeText.trimmingCharacters(in: .whitespaces).isEmpty)
            Text(bridgeRejected ? "That is not a voice bridge address. It looks like http://192.168.1.10:47830/voice/ followed by a long code." : "Optional, for live voice without an OpenAI key on this iPhone. Run bin/voice-bridge.mjs on your Mac and enter the address it gives.")
                .font(.allo(.footnote)).foregroundStyle(bridgeRejected ? Color.orange : Color.secondary)
        }
    }

    private func saveBridge() {
        bridgeRejected = !voice.setBridge(bridgeText)
        if !bridgeRejected { editingBridge = false }
    }
}
