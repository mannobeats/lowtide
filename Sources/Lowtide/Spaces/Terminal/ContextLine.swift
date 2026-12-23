import LowtideKit
import SwiftUI

/// The line under the terminal, about the pane with the keyboard: its folder
/// and branch on the left; what runs and for how long, or how the last
/// command ended, on the right. Only what is known.
struct ContextLine: View {
    @Environment(\.palette) private var palette
    let session: TerminalSession
    private var feed = TerminalReceiptFeed.shared

    init(session: TerminalSession) { self.session = session }

    var body: some View {
        let _ = feed.version
        HStack(spacing: Space.md) {
            place
            Spacer(minLength: Space.md)
            if let running = session.running {
                RunningCommand(session: session, running: running)
            } else if let receipt = TerminalSessions.shared.receipt(session.id), tells(receipt) {
                ReceiptChip(receipt: receipt, last: matching(receipt))
            } else if let last = session.last {
                LastCommand(session: session, block: last)
            }
        }
        .font(.ui(.xs))
        .foregroundStyle(palette.ink3.color)
        .padding(.leading, TerminalDecor.gutter)
        .padding(.trailing, Space.md)
        .frame(height: 30)
        .hairline(.top)
        .animation(Motion.fast, value: session.running)
        .animation(Motion.fast, value: session.last?.id)
        .animation(Motion.fast, value: session.git)
    }

    @ViewBuilder private var place: some View {
        if session.isLocal {
            FolderMenu(session: session)
            if let git = session.git { GitChip(git: git) }
        } else {
            HStack(spacing: 6) {
                ProgramIcon(session: session)
                Text(session.tab.title.masked).lineLimit(1).privacyBlur()
                if let host = RemoteStore.shared.host(session.tab.hostID) {
                    Sensitive(text: "\(host.username)@\(host.hostname)", font: .mono(.xxs)).lineLimit(1)
                }
            }
        }
    }

    /// Whether the receipt still has something to say: a finding stays until
    /// it is dismissed; a tally only while it is about the newest command,
    /// and only when it counted something.
    private func tells(_ receipt: TerminalSessions.Receipt) -> Bool {
        if receipt.verdict != .info { return true }
        guard receipt.summary != "0 hosts · 0 files" else { return false }
        return session.last == nil || matching(receipt) != nil
    }

    /// The receipt is about the command that just ended here.
    private func matching(_ receipt: TerminalSessions.Receipt) -> CommandBlock? {
        session.last.flatMap { $0.command?.trimmingCharacters(in: .whitespaces) == receipt.command.trimmingCharacters(in: .whitespaces) ? $0 : nil }
    }
}

/// The folder: a click opens its menu.
private struct FolderMenu: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    let session: TerminalSession

    var body: some View {
        Menu {
            Button("Copy Path") { Files.copy(session.currentDirectory()) }
            Button("Show in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: session.currentDirectory())) }
            Divider()
            Button("New Terminal Here") { SessionStore.shared.openLocal(cwd: session.currentDirectory()) }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "folder").font(.system(size: 11))
                Text(Self.shorten(Paths.tilde(session.cwd)).masked).lineLimit(1).truncationMode(.head).privacyBlur()
            }
            .foregroundStyle((hovering ? palette.ink : palette.ink2).color)
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .help(session.cwd.masked)
    }

    /// The last folders say where you are: `~/…/lowtide/Sources`.
    static func shorten(_ path: String) -> String {
        guard path.count > 48 else { return path }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count > 4 else { return path }
        return "\(parts[0])/…/\(parts.suffix(3).joined(separator: "/"))"
    }
}

private struct GitChip: View {
    @Environment(\.palette) private var palette
    let git: GitGlance

    private var summary: String {
        var parts = [git.changed > 0 ? LowtideKitFormat.count(git.changed, "change") : "No changes"]
        if git.ahead > 0 { parts.append("\(git.ahead) to push") }
        if git.behind > 0 { parts.append("\(git.behind) to pull") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "arrow.triangle.branch").font(.system(size: 10))
            Text(CommandName.fit(git.branch, limit: 32)).lineLimit(1).privacyBlur()
            if git.ahead > 0 { Text("↑\(git.ahead)").monospacedDigit() }
            if git.behind > 0 { Text("↓\(git.behind)").monospacedDigit() }
            if git.changed > 0 {
                Text("\(git.changed)").monospacedDigit().foregroundStyle(palette.warn.color)
                    .contentTransition(.numericText())
                Circle().fill(palette.warn.color).frame(width: 5, height: 5)
            }
        }
        .fixedSize()
        .help(summary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Branch, \(LowtideKitFormat.count(git.changed, "change"))")
    }
}

/// The one clock in the terminal: it ticks only while this is on screen.
private struct RunningCommand: View {
    @Environment(\.palette) private var palette
    let session: TerminalSession
    let running: TerminalSession.Running

    var body: some View {
        HStack(spacing: Space.sm) {
            Circle().fill(palette.brand.color).frame(width: 6, height: 6)
            if let command = running.command {
                Text(CommandName.clipped(command).masked).font(.mono(.xxs)).foregroundStyle(palette.ink2.color).lineLimit(1).privacyBlur()
            }
            if let activity = TerminalSessions.shared.activity(session.id), activity.hosts + activity.files > 0 {
                Text("\(LowtideKitFormat.count(activity.hosts, "host")) · \(LowtideKitFormat.count(activity.files, "file"))").monospacedDigit().fixedSize()
            }
            TimelineView(.periodic(from: running.started, by: WindowVisibility.shared.mainVisible ? 1 : 3600)) { context in
                Text(TerminalTime.clock(max(0, context.date.timeIntervalSince(running.started)))).monospacedDigit()
                    .foregroundStyle(palette.ink2.color)
            }
            .fixedSize()
        }
    }
}

/// How the last command ended.
private struct LastCommand: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    let session: TerminalSession
    let block: CommandBlock

    var body: some View {
        HStack(spacing: 6) {
            if block.failed, let code = block.exitCode {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(palette.bad.color)
                Text("exit \(code)").foregroundStyle(palette.bad.color)
            } else if block.exitCode == 0 {
                Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(palette.ok.color)
            }
            Text(TerminalTime.short(block.duration())).monospacedDigit()
            if session.lastWithOutput?.id == block.id {
                Button { session.copyOutput(of: block) } label: {
                    Image(systemName: "doc.on.doc").font(.system(size: 10))
                        .foregroundStyle((hovering ? palette.ink : palette.ink3).color)
                        .frame(width: 22, height: 22)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .help("Copy output (⇧⌘C)")
                .accessibilityLabel("Copy output")
            }
        }
        .fixedSize()
        .transition(.opacity)
    }
}

/// What the install watch saw the last command do. A click opens the receipt.
private struct ReceiptChip: View {
    @Environment(\.palette) private var palette
    @State private var hovering = false
    let receipt: TerminalSessions.Receipt
    let last: CommandBlock?

    var body: some View {
        let tone: Tone = switch receipt.verdict {
        case .alert: .bad
        case .notice: .warn
        case .info: last?.failed == true ? .bad : .ok
        }
        HStack(spacing: Space.xs) {
            Button {
                RunsStore.shared.focus = receipt.runID.flatMap { UInt64($0) }
                AppModel.shared.open(.history)
            } label: {
                HStack(spacing: Space.sm) {
                    Image(systemName: receipt.verdict == .alert ? "xmark.shield.fill" : receipt.verdict == .notice ? "exclamationmark.triangle.fill"
                        : last?.failed == true ? "xmark" : "checkmark")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(tone.color(palette).color)
                    if let last, last.failed, let code = last.exitCode { Text("exit \(code)").foregroundStyle(palette.bad.color) }
                    Text(TerminalTime.short(last?.duration() ?? receipt.ended.timeIntervalSince(receipt.started))).monospacedDigit()
                    Text(receipt.summary.masked).lineLimit(1)
                }
                .foregroundStyle((hovering ? palette.ink : receipt.verdict == .info ? palette.ink3 : palette.ink2).color)
                .padding(.horizontal, Space.sm)
                .frame(height: 22)
                .background((receipt.verdict == .info ? (hovering ? palette.hover : palette.hover.opacity(0)) : tone.soft(palette)).color, in: .capsule)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help("Open the receipt")
            if receipt.verdict != .info {
                IconButton("xmark", help: "Dismiss") { TerminalSessions.shared.dismiss(receipt.sessionID) }.scaleEffect(0.8)
            }
        }
        .transition(.opacity)
    }
}

/// Re-renders the line when the install watch hands a receipt back.
@Observable
final class TerminalReceiptFeed {
    static let shared = TerminalReceiptFeed()
    private(set) var version = 0

    func start() {
        TerminalSessions.shared.observe {
            Task { @MainActor in TerminalReceiptFeed.shared.version += 1 }
        }
    }
}
