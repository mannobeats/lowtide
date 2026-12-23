import LowtideKit
import SwiftUI

/// One model: what it is, and download, use or remove.
struct ModelRow: View {
    @Environment(\.palette) private var palette
    @Bindable private var dictation = Dictation.shared
    @State private var hovering = false
    let model: VoiceModelInfo
    @Binding var confirm: ConfirmRequest?

    init(model: VoiceModelInfo, confirm: Binding<ConfirmRequest?>) {
        self.model = model
        _confirm = confirm
    }

    var body: some View {
        let status = dictation.status
        let installed = dictation.installed.contains(model.id)
        let selected = dictation.prefs.model == model.id
        let download = status.download
        let fetching = download?.model == model.id && download?.error == nil
        let busy = download != nil && download?.error == nil
        let failed = download?.model == model.id ? download?.error : nil
        HStack(spacing: Space.md) {
            Image(systemName: selected && installed ? "checkmark.circle.fill" : "circle")
                .font(.ui(.base))
                .foregroundStyle((selected && installed ? palette.brand : palette.ink4).color)
                .opacity(installed ? 1 : 0)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.name).font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color)
                Text("\(model.languages) · \(model.note)").font(.ui(.xs)).foregroundStyle(palette.ink3.color).lineLimit(1)
                if let state = stateLine(selected: selected, installed: installed) {
                    Text(state).font(.ui(.xs)).foregroundStyle((status.modelState == .error ? palette.bad : palette.brand).color).padding(.top, 2)
                }
                if let failed, !failed.isEmpty {
                    Text(failed).font(.ui(.xs)).foregroundStyle(palette.bad.color).padding(.top, 2)
                }
                if fetching, let download {
                    HStack(spacing: Space.sm) {
                        Meter(value: download.progress)
                        Text(LowtideFormat.percent(download.progress)).font(.ui(.xxs)).monospacedDigit()
                            .foregroundStyle(palette.ink3.color).frame(width: 36, alignment: .trailing)
                    }
                    .padding(.top, Space.xs)
                }
            }
            Spacer(minLength: Space.sm)
            Text(LowtideFormat.bytes(model.bytes)).font(.ui(.xs)).foregroundStyle(palette.ink3.color).monospacedDigit()
            if installed {
                IconButton("trash", help: "Move \(model.name) to the Trash") { askRemove() }
                    .opacity(hovering ? 1 : 0)
            } else if fetching {
                Button("Cancel") { dictation.cancelDownload() }.buttonStyle(.lowtide(.quiet, size: .small))
            } else {
                Button {
                    dictation.download(model.id)
                } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.lowtide(.secondary, size: .small))
                .disabled(busy)
                .help(busy ? "One download at a time" : "Download \(LowtideFormat.bytes(model.bytes)) from Hugging Face")
            }
        }
        .padding(.horizontal, Space.sm)
        .frame(minHeight: 48)
        .background((hovering && installed ? palette.hover : ColorValue(r: 0, g: 0, b: 0, a: 0)).color,
                    in: .rect(cornerRadius: Radius.md))
        .contentShape(.rect(cornerRadius: Radius.md))
        .onHover { hovering = $0 }
        .onTapGesture { if installed { dictation.prefs.model = model.id } }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            if installed {
                Button("Use \(model.name)") { dictation.prefs.model = model.id }.disabled(selected)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([VoicePaths.folder(model.id)]) }
                Divider()
                Button("Move to Trash…") { askRemove() }
            } else if !fetching {
                Button("Download \(LowtideFormat.bytes(model.bytes))") { dictation.download(model.id) }.disabled(busy)
            } else {
                Button("Cancel Download") { dictation.cancelDownload() }
            }
        }
        .animation(Motion.fast, value: hovering)
        .animation(Motion.base, value: fetching)
    }

    /// Why the chosen model isn't ready yet, or that it is.
    private func stateLine(selected: Bool, installed: Bool) -> String? {
        guard selected, installed, dictation.enabled else { return nil }
        let status = dictation.status
        guard status.modelID.isEmpty || status.modelID == model.id else { return nil }
        if (status.modelState == .error || status.modelState == .loading), !status.modelMessage.isEmpty {
            return status.modelMessage
        }
        // Ready is what it looks like; only what isn't gets a line.
        return status.modelState == .ready || status.modelState == .asleep ? nil : status.modelState.title
    }

    private func askRemove() {
        confirm = ConfirmRequest(
            title: "Remove \(model.name)?",
            message: "It goes to the Trash. You can download it again any time.",
            confirm: "Move to Trash") { [id = model.id] in Dictation.shared.remove(id) }
    }
}

/// Words to expect and words to swap, edited in a sheet.
struct WordsSheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Binding var prefs: VoicePrefs
    @State private var words = ""
    @State private var pairs: [Replacement] = []

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            Text("Names and jargon").font(.title(.lg))
            VStack(alignment: .leading, spacing: 6) {
                Text("Words to expect").font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color)
                Text("Separated by commas. Only the Qwen models use these.").font(.ui(.xs)).foregroundStyle(palette.ink3.color)
                TextEditor(text: $words)
                    .font(.ui(.sm))
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(height: 76)
                    .background(palette.fill.color, in: .rect(cornerRadius: Radius.md))
                    .overlay(RoundedRectangle(cornerRadius: Radius.md).strokeBorder(palette.lineStrong.color))
                    .overlay(alignment: .topLeading) {
                        if words.isEmpty {
                            Text("Lowtide, Kubernetes, Anaïs").font(.ui(.sm)).foregroundStyle(palette.ink4.color)
                                .padding(.horizontal, 11).padding(.vertical, 6).allowsHitTesting(false)
                        }
                    }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Replacements").font(.ui(.sm, .medium)).foregroundStyle(palette.ink.color)
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach($pairs.indices, id: \.self) { index in
                            HStack(spacing: Space.sm) {
                                TextField("lowtide", text: $pairs[index].spoken).textFieldStyle(.roundedBorder)
                                    .accessibilityLabel("Spoken")
                                Text("becomes").font(.ui(.xs)).foregroundStyle(palette.ink4.color)
                                TextField("Lowtide", text: $pairs[index].typed).textFieldStyle(.roundedBorder)
                                    .accessibilityLabel("Typed")
                                IconButton("xmark", help: "Remove this replacement") { pairs.remove(at: index) }
                            }
                        }
                    }
                }
                .frame(maxHeight: 220)
                .fixedSize(horizontal: false, vertical: pairs.count < 6)
                Button {
                    pairs.append(Replacement(spoken: "", typed: ""))
                } label: {
                    Label("Add a Replacement", systemImage: "plus")
                }
                .buttonStyle(.lowtide(.quiet, size: .small))
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(.secondary)
                Button("Save") { save() }.keyboardShortcut(.defaultAction).buttonStyle(.primary)
            }
        }
        .padding(Space.xl)
        .frame(width: 520)
        .onAppear {
            words = prefs.vocabulary.joined(separator: ", ")
            pairs = prefs.replacements
        }
    }

    private func save() {
        prefs.vocabulary = words.split(whereSeparator: { $0 == "," || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        prefs.replacements = pairs
            .map { Replacement(spoken: $0.spoken.trimmingCharacters(in: .whitespaces), typed: $0.typed.trimmingCharacters(in: .whitespaces)) }
            .filter { !$0.spoken.isEmpty }
        dismiss()
    }
}

/// What was dictated lately, and how long it's kept.
struct DictationHistorySection: View {
    @Environment(\.palette) private var palette
    @Bindable private var dictation = Dictation.shared
    @Binding var confirm: ConfirmRequest?
    @State private var all = false

    static let keep: [(Int, String)] = [(1, "1 day"), (7, "7 days"), (30, "30 days"), (90, "90 days"), (0, "Until cleared")]
    /// Shown before "Show All".
    private static let few = 4

    var body: some View {
        let kept = dictation.history.count
        if dictation.prefs.history && kept > 0 {
            Pane("Recent", subtitle: kept > Self.few ? kept.formatted() : nil) {
                Button("Paste Last") { dictation.pasteLast() }
                    .buttonStyle(.lowtide(.secondary, size: .small))
                    .help("Into the app behind Lowtide")
                options
            } content: {
                HistoryList(entries: all ? dictation.history : Array(dictation.history.prefix(Self.few)), scrolls: all)
                if kept > Self.few {
                    Button(all ? "Show Fewer" : "Show All") { withAnimation(Motion.base) { all.toggle() } }
                        .buttonStyle(.lowtide(.quiet, size: .small))
                        .padding(.horizontal, Space.sm)
                        .padding(.bottom, Space.sm)
                }
            }
        } else {
            PrefsGroup {
                PrefsRow("Keep history", hint: dictation.prefs.history ? "On this Mac only. Nothing yet" : nil) {
                    PrefsSwitch("Keep history", isOn: $dictation.prefs.history)
                }
            }
        }
    }

    private var options: some View {
        IconMenu("ellipsis", help: "History options") {
            Picker("Keep For", selection: $dictation.prefs.keepDays) {
                ForEach(Self.keep, id: \.0) { Text($0.1).tag($0.0) }
            }
            .pickerStyle(.menu)
            Menu("Never Kept From") {
                ForEach(dictation.prefs.excluded) { app in
                    Button("Allow \(app.name)") { dictation.prefs.excluded.removeAll { $0.bundleId == app.bundleId } }
                }
                if dictation.prefs.excluded.isEmpty { Text("Right-click a dictation to leave its app out") }
            }
            Divider()
            Button("Clear History…") {
                confirm = ConfirmRequest(title: "Clear dictation history?", message: "This can’t be undone.",
                                         confirm: "Clear History") { Dictation.shared.forget(nil) }
            }
            Button("Stop Keeping History…") {
                confirm = ConfirmRequest(title: "Stop keeping history?", message: "What was kept is cleared. Stats keep counting.",
                                         confirm: "Stop and Clear") { Dictation.shared.stopHistory() }
            }
        }
    }
}

/// What was dictated, newest first.
private struct HistoryList: View {
    private var dictation = Dictation.shared
    @State private var selected: Int64?
    let entries: [DictationEntry]
    let scrolls: Bool

    init(entries: [DictationEntry], scrolls: Bool) {
        self.entries = entries
        self.scrolls = scrolls
    }

    var body: some View {
        Group {
            if scrolls {
                ScrollView { LazyVStack(spacing: 0) { rows } }.frame(height: 420)
            } else {
                VStack(spacing: 0) { rows }
            }
        }
        .padding(.horizontal, Space.sm)
        .padding(.bottom, Space.sm)
        .onDeleteCommand { if let selected { dictation.forget(selected) } }
        .onCopyCommand {
            guard let entry = entries.first(where: { $0.id == selected }) else { return [] }
            return [NSItemProvider(object: entry.text as NSString)]
        }
    }

    private var rows: some View {
        ForEach(entries) { entry in
            HistoryRow(entry: entry, selected: selected == entry.id) { selected = entry.id }
        }
    }
}

private struct HistoryRow: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    let entry: DictationEntry
    let selected: Bool
    let select: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: Space.md) {
            icon.padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.text)
                    .font(.ui(.sm))
                    .foregroundStyle(palette.ink.color)
                    .lineLimit(selected ? nil : 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .privacyBlur()
                Text(meta).font(.ui(.xxs)).foregroundStyle(palette.ink3.color).monospacedDigit().privacyBlur()
            }
            HStack(spacing: 0) {
                IconButton("doc.on.doc", help: "Copy") { copy() }
                IconButton("xmark", help: "Forget") { Dictation.shared.forget(entry.id) }
            }
            .opacity(hovering || selected ? 1 : 0)
        }
        .padding(.horizontal, Space.sm)
        .padding(.vertical, Space.sm)
        .background((selected ? palette.selected : hovering ? palette.hover : palette.hover.opacity(0)).color, in: .rect(cornerRadius: Radius.md))
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .onTapGesture(perform: select)
        .contextMenu {
            Button("Copy") { copy() }
            if !entry.bundleId.isEmpty {
                Button("Never Keep from \(entry.app.isEmpty ? entry.bundleId : entry.app)") { Dictation.shared.leaveOut(entry) }
            }
            Divider()
            Button("Forget") { Dictation.shared.forget(entry.id) }
        }
        .animation(Motion.fast, value: hovering)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var icon: some View {
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: entry.bundleId) {
            FileIcon(path: app.path, size: 24)
        } else {
            NavIcon("dictation", filled: false, size: 16).foregroundStyle(palette.ink3.color).frame(width: 24, height: 24)
        }
    }

    private var meta: String {
        let when = entry.date.formatted(.relative(presentation: .named))
        return entry.app.isEmpty ? when : "\(entry.app), \(when)"
    }

    private func copy() {
        Files.copy(entry.text)
    }
}
