import ApplicationServices
import AppKit
import SwiftUI

/// Whether macOS lets ShibaNotch move other apps' windows. Asked only once Snap zones is on.
@MainActor
enum WindowAccess {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows macOS's own prompt, which points at the Accessibility list.
    static func ask() {
        // kAXTrustedCheckOptionPrompt's value: Swift 6 treats that C global as shared state.
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    static func openSettings() {
        let pane = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        if let url = URL(string: pane) { NSWorkspace.shared.open(url) }
    }
}

/// The Accessibility status under the Snap zones switch. macOS sends no notice when the grant
/// changes, so it is read again when the window comes forward and every few seconds while shown.
struct SnapAccessRow: View {
    let model: AppModel
    @State private var isTrusted = WindowAccess.isTrusted
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        LabeledContent("Accessibility") {
            if isTrusted {
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Theme.statusSuccess)
            } else {
                Button("Allow in System Settings…") {
                    WindowAccess.ask()
                    WindowAccess.openSettings()
                }
            }
        }
        .onChange(of: appearsActive) { _, active in
            if active { refresh() }
        }
        .task {
            while !Task.isCancelled {
                refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        if !isTrusted {
            Text("Snap zones moves other apps' windows, which macOS only allows once "
                + "ShibaNotch is turned on in Privacy & Security → Accessibility.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// Tells the model every time: access granted while this page was closed must still
    /// start the watcher, and starting it again is a no-op.
    private func refresh() {
        isTrusted = WindowAccess.isTrusted
        model.snapAccessChanged()
    }
}
