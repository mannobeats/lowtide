import LowtideKit
import SwiftUI

/// Settings › Advanced: the privileged helper (removals without a password).
struct AppsSettingsSection: View {
    @Environment(\.palette) private var palette
    @State private var state = PrivilegedHelper.state
    @State private var answering: Bool?
    @State private var error: String?

    var body: some View {
        Section {
            LabeledContent {
                switch state {
                case .on:
                    HStack(spacing: Space.sm) {
                        Label(answering == false ? "Approved, not answering" : "On", systemImage: answering == false ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle((answering == false ? palette.warn : palette.ok).color)
                            .labelStyle(.titleAndIcon)
                        Button("Turn Off") { turnOff() }
                    }
                case .approval:
                    Button("Open Login Items…") { enable() }
                case .off:
                    Button("Allow…") { enable() }
                case .unavailable:
                    Text("In the installed app only").foregroundStyle(.secondary)
                }
            } label: {
                Text("Remove apps without a password")
                Text(detail)
            }
        } header: {
            Text("Privileged helper")
        } footer: {
            if let error { Text(error).foregroundStyle(palette.bad.color) }
        }
        // Approval happens in System Settings: look again on coming back.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .task { refresh() }
    }

    private var detail: String {
        switch state {
        case .on: "Installers’ files go to the Trash without asking"
        case .approval: "Switch on Lowtide in Login Items"
        case .off: "Approve once, and removals stop asking"
        case .unavailable: "Development build"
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
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func turnOff() {
        Task {
            do {
                try await PrivilegedHelper.disable()
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
            refresh()
        }
    }
}
