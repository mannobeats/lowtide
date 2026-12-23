import LowtideKit
import SwiftUI

/// A run's detail views: the summary, or one of its sections in full.
enum RunView: String, Hashable { case summary, hosts, processes, files }

/// What each rule in `RunRules` and `RunWriteUp` means, and what to do.
struct RuleHelp {
    /// The section the evidence lives in.
    var look: RunView?
    var means: String
    /// The rule, named for people.
    var name: String
    var todo: String

    static let all: [String: RuleHelp] = [
        "applescript": RuleHelp(look: .processes, means: "AppleScript can drive other apps and fake password prompts.", name: "AppleScript", todo: "If you didn't expect it, remove the package."),
        "background": RuleHelp(means: "It was still running when this was written up.", name: "Still running", todo: "Nothing, if you sent it to the background."),
        "credentials": RuleHelp(look: .files, means: "Files that hold keys or tokens changed during the install.", name: "Credentials changed", todo: "Check each file. Rotate any token you can't account for."),
        "cron": RuleHelp(look: .processes, means: "It scheduled something to run again later.", name: "Scheduled job", todo: "Run crontab -l and remove lines you didn't add."),
        "decode": RuleHelp(look: .processes, means: "Base64 often hides a second script.", name: "Hidden data decoded", todo: "Read the install script before running it again."),
        "download": RuleHelp(look: .processes, means: "It fetched something the registry never checked.", name: "Extra download", todo: "Check the address is the package's own site."),
        "executable": RuleHelp(look: .processes, means: "Normal for packages that ship binaries.", name: "Made executable", todo: "Nothing, unless the file is somewhere odd."),
        "inline-code": RuleHelp(look: .processes, means: "A script ran code from its command line.", name: "Inline code", todo: "Read the command; most are harmless."),
        "keychain": RuleHelp(look: .processes, means: "Installs have no reason to touch the keychain.", name: "Keychain access", todo: "Remove the package, then check Keychain Access for changes."),
        "left-running": RuleHelp(look: .processes, means: "A process it started outlived it.", name: "Left running", todo: "Stop it unless you know the tool."),
        "quarantine": RuleHelp(look: .processes, means: "Without the flag, Gatekeeper won't check the file before it first runs.", name: "Gatekeeper bypass", todo: "Check where the file came from."),
        "service": RuleHelp(look: .processes, means: "It added a service that starts again at login.", name: "Background service", todo: "See it in Protection → Permissions."),
        "socket": RuleHelp(look: .processes, means: "Raw sockets are how reverse shells work.", name: "Raw network socket", todo: "Stop the process, remove the package, check what it reached."),
        "ssh": RuleHelp(look: .processes, means: "Often a Git dependency, sometimes a way out for data.", name: "SSH connection", todo: "Check the host is a Git server you use."),
        "startup": RuleHelp(look: .files, means: "Something now runs at every login or new terminal.", name: "Start-up changed", todo: "Open each file and remove what you didn't add."),
        "sudo": RuleHelp(look: .processes, means: "Administrator rights can change anything on the Mac.", name: "Administrator rights", todo: "Don't type your password into a prompt you didn't expect."),
        "unexpected-host": RuleHelp(look: .hosts, means: "It talked to hosts outside its registry.", name: "Outside the registry", todo: "Check how much was sent, and by what."),
    ]
}

extension Severity {
    var findingLabel: String { self == .alert ? "Needs a look" : self == .notice ? "Worth knowing" : "Note" }
}

/// Each finding, opening to the rule that raised it, the evidence, what it
/// means and what to do.
struct RunFindings: View {
    @Environment(\.palette) private var palette
    let findings: [RunFinding]
    let onLook: (RunView) -> Void

    var body: some View {
        if !findings.isEmpty {
            Pane("Findings", subtitle: "\(findings.count)") {
                RowStack(items: findings.enumerated().map { Indexed(index: $0.offset, value: $0.element) }) { item in
                    row(item.value)
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ finding: RunFinding) -> some View {
        let text = Text(finding.text.masked)
            .font(.ui(.sm))
            .foregroundStyle((finding.severity == .info ? palette.ink2 : palette.ink).color)
            .lineLimit(2)
            .truncationMode(.tail)
            .help(finding.text.masked)
            .frame(maxWidth: .infinity, alignment: .leading)
            .multilineTextAlignment(.leading)
        // Receipts saved before findings named their rule.
        if let rule = finding.rule, let help = RuleHelp.all[rule] {
            ExpandRow {
                HStack(spacing: Space.sm + 2) {
                    VerdictDot(severity: finding.severity, size: 6)
                    text
                }
            } detail: {
                HStack(spacing: Space.sm) {
                    Badge(finding.severity.findingLabel, tone: finding.severity.tone)
                    Text(help.name).font(.ui(.xs, .medium)).foregroundStyle(palette.ink2.color)
                }
                if !finding.evidence.isEmpty { Evidence(finding: finding) }
                Text(help.means).foregroundStyle(palette.ink2.color).frame(maxWidth: 560, alignment: .leading)
                Text(help.todo).foregroundStyle(palette.ink3.color)
                    .frame(maxWidth: 560, alignment: .leading)
                if let look = help.look {
                    Button("Open \(look.rawValue.capitalized)") { onLook(look) }
                        .buttonStyle(.lowtide(.secondary, size: .small))
                }
            }
        } else {
            HStack(spacing: Space.sm + 2) {
                VerdictDot(severity: finding.severity, size: 6)
                text
            }
            .padding(.horizontal, Space.lg)
            .padding(.vertical, Space.sm)
            .frame(minHeight: 38)
        }
    }
}

/// An item with its position, for lists of plain values.
struct Indexed<Value>: Identifiable {
    let index: Int
    let value: Value
    var id: Int { index }
}

/// The paths, hosts or command line behind a finding.
private struct Evidence: View {
    @Environment(\.palette) private var palette
    let finding: RunFinding

    var body: some View {
        if finding.rule == "unexpected-host" {
            Text(finding.evidence.joined(separator: ", ").masked)
                .font(.mono(.xxs)).foregroundStyle(palette.ink2.color).textSelection(.enabled)
        } else {
            VStack(alignment: .leading, spacing: Space.xs) {
                ForEach(Array(finding.evidence.enumerated()), id: \.offset) { _, item in
                    if item.hasPrefix("/") || item.hasPrefix("~/") {
                        PathLine(path: item)
                    } else {
                        HStack(alignment: .top, spacing: Space.sm) {
                            Text(item)
                                .font(.mono(.xxs)).foregroundStyle(palette.ink2.color)
                                .textSelection(.enabled)
                                .privacyBlur()
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button("Copy") { FileActions.copy(item, what: "Command") }
                                .buttonStyle(.lowtide(.quiet, size: .small))
                        }
                    }
                }
            }
        }
    }
}
