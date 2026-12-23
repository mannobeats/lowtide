import LowtideKit
import SwiftUI

/// Developer › Snippets: saved commands as cards of code, run on any host
/// or terminal.
struct SnippetsPage: View {
    @Environment(\.palette) private var palette
    private var remote = RemoteStore.shared
    @State private var editing: SnippetDraft?
    @State private var confirm: ConfirmRequest?
    @State private var filter = ""
    @State private var selection = RowSelection()
    @State private var columns = 2
    @FocusState private var focused: Bool

    private var all: [Snippet] { remote.snapshot.snippets }

    private var visible: [Snippet] {
        let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return all }
        return all.filter { "\($0.name) \($0.content) \($0.tags ?? "")".lowercased().contains(q) }
    }

    private var selected: Snippet? { all.first { selection.ids.contains($0.id) } }

    var body: some View {
        VStack(spacing: 0) {
            PageHeader("Snippets", description: all.isEmpty ? nil : LowtideKitFormat.count(all.count, "command"), action: {
                if all.count > 6 { FilterField(text: $filter, prompt: "Filter", width: 200) }
                if !all.isEmpty {
                    Button { editing = SnippetDraft() } label: { Label("New snippet", systemImage: "plus") }.buttonStyle(.primary)
                }
            })
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task { await remote.load() }
        .sheet(item: $editing) { draft in SnippetEditor(draft: draft) { editing = nil } }
        .confirmation($confirm)
    }

    @ViewBuilder private var content: some View {
        if !remote.loaded {
            DevList { SkeletonRows(count: 4, rowHeight: 56).card() }
        } else if let error = remote.error {
            ErrorState(message: error) { Task { await remote.load() } }
        } else if all.isEmpty {
            EmptyState("No snippets yet", art: "developer", message: "The commands you keep retyping, one click away on any host.") {
                Button("New snippet") { editing = SnippetDraft() }.buttonStyle(.primary)
            }
        } else {
            let list = visible
            let order = list.map(\.id)
            DevList {
                if list.isEmpty {
                    Text("Nothing matches “\(filter)”").font(.ui(.sm)).foregroundStyle(palette.ink3.color)
                        .frame(maxWidth: .infinity).padding(.top, Space.xxl)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.md, alignment: .top), count: columns), spacing: Space.md) {
                    ForEach(list) { snippet in
                        SnippetCard(snippet: snippet, selected: selection.ids.contains(snippet.id),
                                    onSelect: {
                                        selection.click(snippet.id, in: order, [])
                                        focused = true
                                    },
                                    onEdit: { editing = SnippetDraft(snippet) },
                                    onDelete: { ask(delete: snippet) })
                    }
                }
                .onGeometryChange(for: Int.self) { max(1, Int($0.size.width / 340)) } action: { columns = $0 }
            }
            .rowKeys($selection, order: order, step: columns, focus: $focused) { if let selected { ask(delete: selected) } }
            .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
                selection.move(press.key == .leftArrow ? -1 : 1, in: order, extending: false)
                return .handled
            }
            .onKeyPress(.return) {
                guard let selected else { return .ignored }
                SnippetRun.present(selected)
                return .handled
            }
        }
    }

    private func ask(delete snippet: Snippet) {
        confirm = ConfirmRequest(title: "Delete “\(snippet.name)”?", message: "", confirm: "Delete") {
            Task { await RemoteStore.shared.delete(snippet) }
        }
    }
}

/// Code on the terminal's own ground.
struct CodePreview: View {
    @Environment(\.palette) private var palette
    let code: String
    var lines = 3
    /// A card's fixed height; free when nil.
    var height: CGFloat?

    var body: some View {
        Text(code.trimmingCharacters(in: .whitespacesAndNewlines).masked)
            .font(.mono(.xs))
            .foregroundStyle(Color(nsColor: TerminalColors.current.foreground))
            .lineSpacing(3)
            .lineLimit(lines)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Space.md)
            .padding(.vertical, Space.md)
            .frame(height: height, alignment: .topLeading)
            .background(Color(nsColor: TerminalColors.current.background), in: .rect(cornerRadius: Radius.md, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.md, style: .continuous).strokeBorder(palette.line.color).allowsHitTesting(false))
    }
}

private struct SnippetCard: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    let snippet: Snippet
    let selected: Bool
    let onSelect: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    private var lastRun: SnippetRuns.Run? { SnippetRunStore.shared.run(snippet.id) }

    private var tags: String {
        (snippet.tags ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "  ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            HStack(spacing: Space.sm) {
                Text(snippet.name.masked).font(.ui(.sm, .semibold)).foregroundStyle(palette.ink.color).lineLimit(1).layoutPriority(1)
                Text(tags.masked).font(.ui(.xxs)).foregroundStyle(palette.ink4.color).lineLimit(1)
                Spacer(minLength: 0)
                IconMenu("ellipsis", help: "More") { items }.opacity(hovering ? 1 : 0)
            }
            .frame(height: 24)
            CodePreview(code: snippet.content, lines: 3, height: 78)
            HStack(spacing: Space.sm) {
                status
                Spacer(minLength: Space.sm)
                Button { SnippetRun.present(snippet) } label: { Label("Run", systemImage: "play.fill") }
                    .buttonStyle(.lowtide(.secondary, size: .small))
            }
        }
        .padding(Space.lg)
        .card()
        .overlay {
            RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
                .strokeBorder(selected ? palette.ring.color : hovering ? palette.lineStrong.color : .clear, lineWidth: selected ? 2 : 1)
                .allowsHitTesting(false)
        }
        .contentShape(.rect(cornerRadius: Radius.lg))
        .onHover { hovering = $0 }
        .animation(Motion.fast, value: hovering)
        .onTapGesture(count: 2, perform: onEdit)
        .simultaneousGesture(TapGesture().onEnded(onSelect))
        .contextMenu { items }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(snippet.name.masked)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// How it went last time, else where it usually runs.
    @ViewBuilder private var status: some View {
        if let run = lastRun {
            Button { SnippetRun.present(snippet, showResults: true) } label: {
                HStack(spacing: 6) {
                    if run.finished {
                        StatusDot(tone: run.failed == 0 ? .ok : .bad)
                        Text(run.failed == 0 ? "Ran on \(LowtideKitFormat.count(run.results.count, "target"))" : "\(run.failed) of \(run.results.count) failed")
                    } else {
                        ProgressView().controlSize(.mini)
                        Text("Running…")
                    }
                }
                .font(.ui(.xs)).foregroundStyle(palette.ink2.color).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Show the results")
        } else if !snippet.targets.isEmpty {
            Text(SnippetRuns.summary(snippet.targets, in: RemoteStore.shared.resolution))
                .font(.ui(.xs)).foregroundStyle(palette.ink3.color).lineLimit(1)
        }
    }

    @ViewBuilder private var items: some View {
        Button("Run…") { SnippetRun.present(snippet) }
        if lastRun != nil { Button("Show Last Results") { SnippetRun.present(snippet, showResults: true) } }
        Button("Type into the Terminal") { insert() }
        Button("Copy Command") { Files.copy(snippet.content) }
        Divider()
        Button("Edit…", action: onEdit)
        Button("Delete…", role: .destructive, action: onDelete)
    }

    private func insert() {
        if SessionStore.shared.typeIntoActive(snippet.content, run: false) {
            AppModel.shared.open(.sessions)
        } else {
            Toasts.shared.show("No terminal is open", tone: .warn, action: "New Terminal") { TerminalActions.newTerminal() }
        }
    }
}

/// A snippet being written.
struct SnippetDraft: Identifiable {
    var id = UUID()
    var snippet: Snippet?
    var name = ""
    var tags = ""
    var content = ""
    var targets: Set<SnippetTarget> = []

    init(_ snippet: Snippet? = nil) {
        self.snippet = snippet
        name = snippet?.name ?? ""
        tags = snippet?.tags ?? ""
        content = snippet?.content ?? ""
        targets = snippet?.targets ?? []
    }
}

private struct SnippetEditor: View {
    @State var draft: SnippetDraft
    @State private var saving = false
    let close: () -> Void

    var valid: Bool {
        !draft.name.trimmingCharacters(in: .whitespaces).isEmpty && !draft.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        DevSheet(draft.snippet == nil ? "New snippet" : "Edit snippet", width: 560) {
            HStack(alignment: .top, spacing: Space.sm) {
                DevField("Name") { TextField("Tail the access log", text: $draft.name).devField() }
                DevField("Tags") { TextField("nginx, prod", text: $draft.tags).devField() }.frame(width: 180)
            }
            DevField("Command") {
                TextEditor(text: $draft.content)
                    .font(.mono(.xs))
                    .devEditor(height: 140)
            }
            DevField("Usually runs on") {
                SnippetTargetPicker(selected: $draft.targets)
            }
        } footer: {
            Button("Cancel", action: close).buttonStyle(.quiet).keyboardShortcut(.cancelAction)
            Button("Save", action: save).buttonStyle(.primary).keyboardShortcut(.defaultAction)
                .disabled(!valid || saving)
        }
    }

    private func save() {
        saving = true
        var snippet = draft.snippet ?? Snippet(name: "", content: "")
        snippet.name = draft.name.trimmingCharacters(in: .whitespaces)
        snippet.content = draft.content
        let tags = draft.tags.trimmingCharacters(in: .whitespaces)
        snippet.tags = tags.isEmpty ? nil : tags
        snippet.targets = draft.targets.filter { $0 != .active }
        Task {
            if await RemoteStore.shared.save(snippet) {
                close()
            }
            saving = false
        }
    }
}
