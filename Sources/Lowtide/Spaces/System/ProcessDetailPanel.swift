import LowtideKit
import SwiftUI

/// One process or app in depth, beside the table: right now, since it
/// started, its family and signature, its connections and where it runs
/// from.
struct ProcessDetailPanel: View {
    @Environment(\.palette) private var palette
    let node: ProcessNode
    let history: [Double]
    let onClose: () -> Void
    let onSelect: (Int32) -> Void
    let onEnd: (ProcessControl.Mode, [ProcessNode]) -> Void
    @State private var detail: ProcessDetail?

    private static let started: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("d MMM HH:mm")
        return f
    }()

    private var isGroup: Bool { node.children != nil }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Space.md) {
                if node.system {
                    Image(systemName: "apple.logo").font(.ui(.xxl)).foregroundStyle(palette.ink2.color).frame(width: 40, height: 40)
                } else {
                    ProcessIcon(app: node.icon, size: 40)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(node.name.masked).font(.ui(.lg, .semibold)).foregroundStyle(palette.ink.color).lineLimit(1)
                        .textSelection(.enabled)
                    HStack(spacing: 4) {
                        Text(isGroup ? "\(node.members.count) processes" : "\(node.process.kind) · \(String(node.process.pid))")
                        if let user = detail?.user, !isGroup { Text("·"); Text(user).privacyBlur() }
                    }
                    .font(.ui(.xs)).monospacedDigit().foregroundStyle(palette.ink3.color).lineLimit(1)
                }
                Spacer(minLength: 0)
                IconButton("xmark", help: "Close", action: onClose)
            }
            .padding(Space.lg)
            .hairline()

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    rightNow
                    if isGroup {
                        members
                    } else if let d = detail, d.pid == node.process.pid {
                        sinceStarted(d)
                        family(d)
                        if !d.connections.isEmpty { connections(d) }
                        whereFrom(d)
                    }
                }
            }
            .scrollContentBackground(.hidden)

            if node.owned, !node.system { actions }
        }
        .background(palette.bg.color)
        .task(id: node.process.pid) {
            detail = nil
            while !Task.isCancelled {
                let next = await ProcessTable.detail(node.process.pid, known: detail)
                if !Task.isCancelled, next != detail { detail = next }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private var actions: some View {
        HStack(spacing: Space.sm) {
            if let path = node.icon ?? node.process.path {
                IconButton("folder", help: "Show in Finder") { Files.reveal([path]) }
            }
            Spacer(minLength: 0)
            if !isGroup, !(detail?.children.isEmpty ?? true), !ProcessControl.isRunningApp(node.process.pid) {
                Button("Quit All") { onEnd(.quitTree, [node]) }.buttonStyle(.lowtide(.secondary, size: .small))
                    .help("Quit it and every process it started")
            }
            Button("Quit") { onEnd(.quit, [node]) }.buttonStyle(.lowtide(.secondary, size: .small))
            Button("Force Quit") { onEnd(.forceQuit, [node]) }.buttonStyle(.lowtide(.destructive, size: .small))
        }
        .padding(.horizontal, Space.lg)
        .padding(.vertical, Space.md)
        .hairline(.top)
    }

    private var rightNow: some View {
        section("Right now", first: true) {
            Sparkline(values: history, maxValue: max(100, history.max() ?? 0))
                .frame(height: 44)
                .overlay(alignment: .bottom) { Hairline() }
                .help("CPU over the last two minutes")
                .padding(.bottom, Space.sm)
            HStack(alignment: .top, spacing: 0) {
                figure("CPU", String(format: "%.1f%%", node.cpu))
                figure("Memory", SystemFormat.memory(node.memory))
                figure("Power", node.watts >= 0.005 ? SystemFormat.watts(node.watts) : "–")
            }
            if node.gpu >= 0.05 { fact("GPU", String(format: "%.1f%%", node.gpu)) }
            if node.diskRate >= 1024 { fact("Disk", SystemFormat.rate(node.diskRate)) }
        }
    }

    private func figure(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title(.lg)).monospacedDigit().foregroundStyle(palette.ink.color).lineLimit(1).minimumScaleFactor(0.8)
            Text(label).font(.ui(.xs)).foregroundStyle(palette.ink3.color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Space.xs)
    }

    private var members: some View {
        section("Processes") {
            VStack(spacing: 0) {
                ForEach(node.children?.prefix(40) ?? []) { child in
                    ChildRow(name: child.name, value: child.cpu >= 0.05 ? String(format: "%.1f%%", child.cpu) : "–") {
                        onSelect(child.process.pid)
                    }
                }
                if node.members.count > 40 {
                    Text("and \(node.members.count - 40) more").font(.ui(.xs)).foregroundStyle(palette.ink3.color)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }
            }
            .padding(.horizontal, -6)
        }
    }

    private func sinceStarted(_ d: ProcessDetail) -> some View {
        section("Since it started") {
            fact("Running for", SystemFormat.running(since: d.started))
                .help("Since \(Self.started.string(from: d.started))")
            fact("CPU time", SystemFormat.cpuTime(d.cpuSeconds))
            if d.gpuSeconds > 0.01 { fact("GPU time", SystemFormat.cpuTime(d.gpuSeconds)) }
            fact("Peak memory", SystemFormat.memory(d.peakMemory))
            fact("Read from disk", LowtideFormat.bytes(d.diskRead))
            fact("Written to disk", LowtideFormat.bytes(d.diskWritten))
            if let threads = d.threads { fact("Threads", threads.formatted()) }
            if let ipc = d.ipc {
                fact("Instructions per cycle", String(format: "%.2f", ipc)).help("Higher means it gets more done per tick of the clock")
            }
        }
    }

    private func family(_ d: ProcessDetail) -> some View {
        section("Family") {
            if let parent = d.parent {
                HStack {
                    Text("Started by").foregroundStyle(palette.ink3.color)
                    Spacer()
                    Button(parent.name.masked) { onSelect(parent.pid) }
                        .buttonStyle(.plain)
                        .foregroundStyle(palette.brand.color)
                        .help("Process \(String(parent.pid))")
                }
                .font(.ui(.xs))
                .padding(.vertical, Space.xs)
            }
            HStack {
                Text("Signed").foregroundStyle(palette.ink3.color)
                Spacer()
                signature(d)
            }
            .font(.ui(.xs))
            .padding(.vertical, Space.xs)
            if !d.children.isEmpty {
                VStack(spacing: 0) {
                    ForEach(d.children.prefix(12), id: \.pid) { child in
                        ChildRow(name: child.name, value: String(child.pid)) { onSelect(child.pid) }
                    }
                    if d.children.count > 12 {
                        Text("and \(d.children.count - 12) more").font(.ui(.xs)).foregroundStyle(palette.ink3.color)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, Space.xs)
                    }
                }
                .padding(.top, Space.xs)
            }
        }
    }

    @ViewBuilder private func signature(_ d: ProcessDetail) -> some View {
        if d.apple {
            Text("Part of macOS").foregroundStyle(palette.ok.color)
        } else if let team = d.team {
            Text("Developer team \(team)").foregroundStyle(palette.ink.color).textSelection(.enabled)
        } else {
            Text("No developer signature").foregroundStyle(palette.warn.color)
        }
    }

    private func connections(_ d: ProcessDetail) -> some View {
        section("Connected to \(LowtideFormat.count(d.connections.count, "server"))") {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(d.connections.prefix(10), id: \.self) { c in
                    Sensitive(text: "\(c.ip):\(c.port)", font: .mono(.xxs))
                        .foregroundStyle(palette.ink2.color)
                }
            }
            Button {
                AppModel.shared.open(.networkLive)
            } label: {
                HStack(spacing: 6) {
                    NavIcon("network", size: 14)
                    Text("See It in Network")
                }
            }
            .buttonStyle(.plain)
            .font(.ui(.xs))
            .foregroundStyle(palette.brand.color)
            .padding(.top, Space.sm)
        }
    }

    private func whereFrom(_ d: ProcessDetail) -> some View {
        section("Where it runs from") {
            VStack(alignment: .leading, spacing: Space.sm) {
                Text(d.path ?? "Unknown").foregroundStyle(palette.ink2.color)
                if let command = d.command, command != d.path {
                    Text(command).foregroundStyle(palette.ink3.color).lineLimit(8)
                }
                if let cwd = d.cwd, cwd != "/" {
                    Text("in \(cwd)").foregroundStyle(palette.ink3.color)
                }
            }
            .font(.mono(.xxs))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .privacyBlur()
        }
    }

    private func section<Content: View>(_ title: String, first: Bool = false, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.ui(.xs, .semibold)).foregroundStyle(palette.ink2.color).padding(.bottom, Space.xs)
            content()
        }
        .padding(.horizontal, Space.lg)
        .padding(.vertical, Space.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { if !first { Hairline() } }
    }

    private func fact(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.lg) {
            Text(label).foregroundStyle(palette.ink3.color)
            Spacer(minLength: 0)
            Text(value).foregroundStyle(palette.ink.color).monospacedDigit().lineLimit(1).truncationMode(.middle)
        }
        .font(.ui(.xs))
        .padding(.vertical, Space.xs)
    }
}

private struct ChildRow: View {
    @Environment(\.palette) private var palette
    let name: String
    let value: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack {
                Text(name.masked).foregroundStyle(palette.ink2.color).lineLimit(1)
                Spacer()
                Text(value).monospacedDigit().foregroundStyle(palette.ink3.color)
            }
            .font(.ui(.xs))
            .padding(.horizontal, 6).padding(.vertical, Space.xs)
            .background((hovering ? palette.hover : palette.hover.opacity(0)).color, in: .rect(cornerRadius: Radius.sm))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Show it")
    }
}
