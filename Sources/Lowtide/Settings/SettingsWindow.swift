import LowtideKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings (⌘,): app-wide choices only, one pane per tab, each exactly as
/// tall as what's in it. Extensions are set up on their own pages.
struct SettingsWindow: View {
    private var themes = ThemeStore.shared

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { SettingsPaneBody { GeneralSettings() } }
            Tab("Appearance", systemImage: "paintpalette") { SettingsPaneBody { AppearanceSettings() } }
            Tab("Permissions", systemImage: "hand.raised") { SettingsPaneBody { PermissionSettings() } }
            Tab("Advanced", systemImage: "wrench.and.screwdriver") { SettingsPaneBody { AdvancedSettings() } }
        }
        .frame(width: 560)
        .environment(\.palette, themes.palette)
        .environment(\.spaceHue, SpaceID.home.hue)
        .tint(themes.palette.brand.color)
        .preferredColorScheme(themes.colorScheme)
    }
}

private struct SettingsPaneBody<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) { content }
            .padding(Space.xl)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct GeneralSettings: View {
    @State private var openAtLogin = LoginItem.isOn
    @AppStorage("showStatusItem") private var showStatusItem = true
    @State private var problem: String?

    var body: some View {
        PrefsGroup {
            PrefsRow("Open at login", hint: problem ?? (LoginItem.needsApproval ? "Waiting for your approval in Login Items" : nil)) {
                if LoginItem.needsApproval {
                    Button("Login Items") { LoginItem.openSettings() }.buttonStyle(.lowtide(.secondary, size: .small))
                }
                PrefsSwitch("Open at login", isOn: $openAtLogin)
            }
            PrefsRow("Show Lowtide in the menu bar") { PrefsSwitch("Show Lowtide in the menu bar", isOn: $showStatusItem) }
        }
        .onChange(of: openAtLogin) { _, wanted in
            guard wanted != LoginItem.isOn else { return }
            do { try LoginItem.set(wanted) } catch {
                problem = error.localizedDescription
                openAtLogin = LoginItem.isOn
            }
        }
        .onAppActivate { openAtLogin = LoginItem.isOn }
        UpdateSettings()
    }
}

private struct UpdateSettings: View {
    @Bindable private var updater = Updater.shared

    var body: some View {
        PrefsGroup("Updates") {
            PrefsRow("Check automatically") { PrefsSwitch("Check for updates automatically", isOn: $updater.automatic) }
            PrefsRow("Lowtide \(SelfUpdate.currentVersion)", hint: status) {
                switch updater.state {
                case .checking:
                    ProgressView().controlSize(.small)
                case .installing(let fraction):
                    ProgressView(value: fraction).frame(width: 120)
                case .available(let release):
                    Button("Release Notes") { NSWorkspace.shared.open(release.page) }.buttonStyle(.lowtide(.quiet, size: .small))
                    Button("Update to \(release.version)") { updater.install() }.buttonStyle(.lowtide(.primary, size: .small))
                default:
                    Button("Check Now") { Task { await updater.check() } }.buttonStyle(.lowtide(.secondary, size: .small))
                }
            }
        }
    }

    private var status: String? {
        switch updater.state {
        case .upToDate: "Up to date"
        case .failed(let message): message
        case .available where !SelfUpdate.canInstall: "This copy can’t replace itself: Update opens the download"
        default: updater.lastCheck.map { "Checked \($0.formatted(.relative(presentation: .named)))" }
        }
    }
}

private struct AppearanceSettings: View {
    @Environment(\.palette) private var palette
    private var themes = ThemeStore.shared
    @State private var importing = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.lg) {
            ThemePicker()
            HStack {
                Text(message ?? "Automatic follows your Mac").font(.ui(.xs)).foregroundStyle(palette.ink3.color)
                Spacer()
                Button("Import Theme…") { importing = true }.buttonStyle(.lowtide(.secondary, size: .small))
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                message = "Added \(try themes.install(url))"
            } catch {
                message = error.localizedDescription
            }
        }
    }
}

private struct PermissionSettings: View {
    /// Bumped on coming back: permissions change in System Settings.
    @State private var tick = 0

    var body: some View {
        let _ = tick
        PrefsGroup {
            ForEach(Permission.allCases) { permission in
                PrefsRow(permission.title, hint: Self.use(permission)) {
                    switch permission.state {
                    case .granted: PrefsAllowed()
                    case .denied: Button("Allow…") { permission.request() }.buttonStyle(.lowtide(.secondary, size: .small))
                    case .unknown where permission == .microphone || permission == .inputMonitoring:
                        Button("Allow…") { permission.request() }.buttonStyle(.lowtide(.secondary, size: .small))
                    case .unknown:
                        Button("Open Settings…") { NSWorkspace.shared.open(permission.settingsURL) }
                            .buttonStyle(.lowtide(.quiet, size: .small))
                    }
                }
            }
        }
        .onAppActivate { tick += 1 }
    }

    private static func use(_ permission: Permission) -> String {
        switch permission {
        case .accessibility: "Type what you dictate, move menu bar icons"
        case .fullDiskAccess: "Find leftovers, secrets and what fills the disk"
        case .microphone: "Dictation, only while you hold the shortcut"
        case .inputMonitoring: "Dictation’s shortcut in every app"
        case .screenRecording: "Pictures of hidden menu bar icons"
        case .automation: "Empty the Trash, eject disks, read login items"
        }
    }
}

private struct AdvancedSettings: View {
    var body: some View {
        PrivilegedSettings()
        PrefsGroup("Files") {
            PrefsRow("Data") { reveal(Paths.data) }
            PrefsRow("Caches") { reveal(Paths.cache) }
            PrefsRow("Logs") { reveal(Paths.logs) }
        }
    }

    private func reveal(_ url: URL) -> some View {
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            .buttonStyle(.lowtide(.secondary, size: .small))
    }
}

/// The helper that removes what an installer put in Applications without
/// asking for a password each time.
private struct PrivilegedSettings: View {
    @State private var state = PrivilegedHelper.state
    @State private var answering: Bool?
    @State private var problem: String?

    var body: some View {
        PrefsGroup("Removing apps") {
            PrefsRow("Without a password", hint: problem ?? hint) {
                switch state {
                case .on:
                    if answering != false { PrefsAllowed(text: "On") }
                    Button("Turn Off") { turnOff() }.buttonStyle(.lowtide(.secondary, size: .small))
                case .approval: Button("Open Login Items…") { enable() }.buttonStyle(.lowtide(.secondary, size: .small))
                case .off: Button("Allow…") { enable() }.buttonStyle(.lowtide(.secondary, size: .small))
                case .unavailable: EmptyView()
                }
            }
        }
        // Approval happens in System Settings: look again on coming back.
        .onAppActivate { refresh() }
        .task { refresh() }
    }

    private var hint: String {
        switch state {
        case .on: answering == false ? "Approved, but not answering. Turn it off and on again" : "Everything still goes to the Trash"
        case .approval: "Switch Lowtide on in Login Items to finish"
        case .off: "Approve once instead of typing it for each removal"
        case .unavailable: "Only in the installed app"
        }
    }

    private func refresh() {
        state = PrivilegedHelper.state
        guard state == .on else {
            answering = nil
            return
        }
        Task { answering = await PrivilegedHelper.ping() }
    }

    private func enable() {
        do {
            state = try PrivilegedHelper.enable()
            problem = nil
        } catch { problem = error.localizedDescription }
    }

    private func turnOff() {
        Task {
            do {
                try await PrivilegedHelper.disable()
                problem = nil
            } catch { problem = error.localizedDescription }
            refresh()
        }
    }
}

extension LoginItem {
    static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)
    }
}
