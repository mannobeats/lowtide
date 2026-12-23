import LowtideKit
import SwiftUI

/// Extensions › Dictation: how it listens, which model hears you, the words
/// to expect, history with its privacy controls, and the stats.
struct DictationPage: View {
    @Environment(\.palette) private var palette
    @Bindable private var dictation = Dictation.shared
    /// Bumped when the app comes back: permissions change in System Settings.
    @State private var tick = 0
    @State private var editingWords = false
    @State private var confirm: ConfirmRequest?

    var body: some View {
        PageScaffold(maxWidth: 820) {
            hero
        } content: {
            if !dictation.enabled {
                DictationDemo()
            } else {
                if dictation.history.isEmpty && dictation.historyLoaded && !dictation.stats.counted {
                    if ready { TryIt() } else { DictationDemo() }
                } else if dictation.stats.counted {
                    DictationSummary(stats: dictation.stats)
                }
                DictationHistorySection(confirm: $confirm)
                settings
                DictationStatsSection()
            }
        }
        .confirmation($confirm)
        .sheet(isPresented: $editingWords) { WordsSheet(prefs: $dictation.prefs) }
        .onAppear {
            dictation.refreshStatus()
            dictation.loadDevices()
            Task {
                await dictation.refreshHistory()
                await dictation.refreshStats()
            }
        }
        .onDisappear { if dictation.recordingShortcut { dictation.recordShortcut(false) } }
        .onAppActivate {
            tick += 1
            dictation.refreshStatus()
        }
    }

    // MARK: Hero

    private var micAllowed: Bool { _ = tick; return Permission.microphone.state == .granted }
    private var tapAllowed: Bool { _ = tick; return dictation.status.shortcutAccess ?? (Permission.accessibility.state == .granted) }
    private var model: VoiceModelInfo? { VoiceModelInfo.named(dictation.prefs.model) }

    private var hero: some View {
        let s = heroState
        return PageHero(s.title, detail: s.detail, art: "dictation") {
            if let action = s.action {
                Button(action.0, action: action.1).buttonStyle(.primary)
            }
            if dictation.enabled {
                IconMenu("ellipsis", help: "More") {
                    Button("Copy Diagnostics") { dictation.copyReport() }
                    Button("Show Log in Finder") { dictation.revealLog() }
                    if dictation.stats.counted {
                        Divider()
                        Button("Reset Stats…") {
                            confirm = ConfirmRequest(title: "Reset dictation stats?", message: "History stays.",
                                                     confirm: "Reset Stats") { Dictation.shared.resetStats() }
                        }
                    }
                    Divider()
                    Button("Turn Off Dictation") { dictation.setEnabled(false) }
                }
            }
        }
    }

    /// Nothing stands between a press and the words.
    private var ready: Bool {
        dictation.status.available && micAllowed && tapAllowed && dictation.installed.contains(dictation.prefs.model)
    }

    /// One sentence that answers "can I dictate now?", and the one thing to do.
    private var heroState: (title: String, detail: String, action: (String, () -> Void)?) {
        let status = dictation.status
        let name = model?.name ?? "a model"
        guard dictation.enabled else {
            return ("Speak, and it’s typed", "In any app. Nothing you say leaves this Mac.",
                    ("Turn On Dictation", { dictation.setEnabled(true) }))
        }
        if !status.available {
            return ("Dictation is missing from this copy", "Install Lowtide again to bring it back.", nil)
        }
        if !micAllowed {
            return ("Dictation needs your microphone", "It only listens while you dictate.",
                    ("Allow Microphone", { Permission.microphone.request() }))
        }
        if !tapAllowed {
            return ("Dictation needs Accessibility", "To hear the shortcut and type into other apps.",
                    ("Allow Accessibility", { Permission.accessibility.request() }))
        }
        if let download = status.download, download.error == nil {
            let named = VoiceModelInfo.named(download.model)?.name ?? download.model
            return ("Downloading \(named), \(LowtideFormat.percent(download.progress))", "Works offline from then on.", nil)
        }
        if !dictation.installed.contains(dictation.prefs.model) {
            return ("One download, then you can talk", "\(name), \(LowtideFormat.bytes(model?.bytes ?? 0)). Works offline from then on.",
                    ("Download \(name)", { dictation.download(dictation.prefs.model) }))
        }
        if status.modelState == .error {
            return ("\(name) didn’t load", status.modelMessage, nil)
        }
        let verb = dictation.prefs.mode == .toggle ? "Tap" : "Hold"
        return ("\(verb) \(dictation.prefs.shortcutLabel) and speak",
                status.modelState == .loading && !status.modelMessage.isEmpty ? status.modelMessage : "In any app. Nothing you say leaves this Mac.",
                nil)
    }

    // MARK: Settings

    @ViewBuilder private var settings: some View {
        listeningGroup
        PrefsGroup("Model") {
            VStack(spacing: Space.xxs) {
                ForEach(VoiceModelInfo.all) { model in
                    ModelRow(model: model, confirm: $confirm)
                }
            }
            .padding(.vertical, Space.sm)
            .padding(.horizontal, -Space.xs)
            PrefsRow("Language") {
                Picker("Language", selection: $dictation.prefs.language) {
                    ForEach(Self.languages, id: \.0) { code, name in
                        Text(name).tag(code)
                        if code == "auto" { Divider() }
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
        }
        textGroup
    }

    private var listeningGroup: some View {
        let recording = dictation.recordingShortcut
        // macOS acts on the Globe key too unless it's set to Do Nothing.
        let globeClash = dictation.prefs.shortcut.usesFn && dictation.status.shortcutAccess != nil && dictation.status.fnUsage != 0
        let note = dictation.prefs.shortcut.note(label: dictation.prefs.shortcutLabel)
        // The picked one isn't plugged in: another stands in until it is.
        let missing = dictation.prefs.microphone.map { picked in
            !dictation.devices.isEmpty && !dictation.devices.contains { $0.uid == picked }
        } ?? false
        return PrefsGroup("Listening") {
            PrefsRow("Shortcut", hint: recording ? "A key, a modifier alone like Right ⌥, or a mouse button" : note) {
                if recording {
                    RecordingLabel()
                    Button("Cancel") { dictation.recordShortcut(false) }.buttonStyle(.lowtide(.quiet, size: .small))
                } else {
                    HStack(spacing: Space.xs) {
                        KeyCap(keys: dictation.prefs.shortcutLabel)
                        if dictation.shortcutSaved {
                            Label("Saved", systemImage: "checkmark")
                                .labelStyle(TightLabelStyle())
                                .font(.ui(.xxs, .medium))
                                .foregroundStyle(palette.ok.color)
                        }
                    }
                    Button("Change") { dictation.recordShortcut(true) }
                        .buttonStyle(.lowtide(.secondary, size: .small))
                        .disabled(!dictation.status.running)
                        .help(dictation.status.running ? "Record a new shortcut" : "Dictation is starting")
                }
            }
            if globeClash {
                PrefsNotice("macOS uses the 🌐 key too",
                            message: "Set “Press 🌐 key to” to Do Nothing.",
                            inset: true) {
                    Button("Open Keyboard Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
                    }
                    .buttonStyle(.lowtide(.secondary, size: .small))
                }
            }
            PrefsRow("Starts and stops", hint: dictation.prefs.mode.hint) {
                Segmented($dictation.prefs.mode, DictationMode.allCases.map { ($0, $0.title) })
            }
            PrefsRow("Microphone", hint: missing ? dictation.status.microphone.map { "Using \($0.masked) until it’s back" } : nil) {
                Picker("Microphone", selection: $dictation.prefs.microphone) {
                    Text("System default").tag(String?.none)
                    if !dictation.devices.isEmpty { Divider() }
                    ForEach(dictation.devices) { device in
                        Text(device.name.masked).tag(String?.some(device.uid))
                    }
                    // A saved microphone that isn't plugged in keeps its place.
                    if let picked = dictation.prefs.microphone, !dictation.devices.contains(where: { $0.uid == picked }) {
                        Text("Not connected").tag(String?.some(picked))
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            if dictation.prefs.microphone == nil {
                PrefsRow("Avoid Bluetooth microphones", hint: "This Mac’s own is clearer and starts at once") {
                    PrefsSwitch("Avoid Bluetooth microphones", isOn: $dictation.prefs.avoidBluetooth)
                }
            }
            PrefsRow("Keep the microphone on", hint: "Hears the moment before you press. The orange dot stays on") {
                PrefsSwitch("Keep the microphone on", isOn: $dictation.prefs.keepReady)
            }
        }
    }

    private var textGroup: some View {
        let prefs = dictation.prefs
        let polish = dictation.status.polishAvailable
        let words = prefs.vocabulary.count + prefs.replacements.count
        return PrefsGroup("Text") {
            PrefsRow("Names and jargon", hint: words == 0 ? nil : LowtideFormat.count(words, "word")) {
                Button("Edit…") { editingWords = true }.buttonStyle(.lowtide(.secondary, size: .small))
            }
            PrefsRow("Remove “um” and “uh”") {
                PrefsSwitch("Remove filler words", isOn: $dictation.prefs.fillers)
            }
            PrefsRow("Polish with Apple Intelligence", hint: polish ? "Adds about a second" : "Turn on Apple Intelligence first") {
                PrefsSwitch("Polish with Apple Intelligence", isOn: Binding(
                    get: { dictation.prefs.polish && polish }, set: { dictation.prefs.polish = $0 }))
                    .disabled(!polish)
            }
            PrefsRow("Show words as you speak") {
                PrefsSwitch("Show words as you speak", isOn: $dictation.prefs.preview)
            }
            PrefsRow("Chime when it listens") {
                PrefsSwitch("Chime when it listens", isOn: $dictation.prefs.sounds)
            }
        }
    }

    /// Parakeet's 25 languages and Qwen's most spoken ones.
    static let languages: [(String, String)] = [
        ("auto", "Detect"), ("en", "English"), ("fr", "French"), ("de", "German"), ("es", "Spanish"),
        ("it", "Italian"), ("pt", "Portuguese"), ("nl", "Dutch"), ("pl", "Polish"), ("ru", "Russian"),
        ("uk", "Ukrainian"), ("sv", "Swedish"), ("da", "Danish"), ("fi", "Finnish"), ("el", "Greek"),
        ("zh", "Chinese (Qwen)"), ("ja", "Japanese (Qwen)"), ("ko", "Korean (Qwen)"), ("ar", "Arabic (Qwen)"),
        ("hi", "Hindi (Qwen)"),
    ]
}

/// "Press your shortcut…", breathing while the helper waits for it.
private struct RecordingLabel: View {
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false

    var body: some View {
        Text("Press your shortcut…")
            .font(.ui(.xs, .medium))
            .foregroundStyle(palette.brand.color)
            .opacity(dim ? 0.45 : 1)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever()) { dim = true }
            }
    }
}

/// The first dictation, right here: a field to speak into.
private struct TryIt: View {
    @Environment(\.palette) private var palette
    private var dictation = Dictation.shared
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Click here, then hold \(dictation.prefs.shortcutLabel) and say something", text: $text, axis: .vertical)
            .textFieldStyle(.plain)
            .font(.ui(.lg))
            .lineLimit(3...6)
            .focused($focused)
            .padding(Space.xl)
            .card()
            .overlay {
                RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
                    .strokeBorder(palette.ring.color, lineWidth: 2)
                    .opacity(focused ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .animation(Motion.fast, value: focused)
    }
}
