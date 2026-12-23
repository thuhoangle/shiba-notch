import NotchCore
import SwiftUI

struct GeneralSettingsView: View {
    let model: AppModel
    @State private var loginItem = LoginItem()
    @State private var displays = DisplayChoice.attached()
    @AppStorage(NotchGeometry.displayKey) private var display = ""
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        Form {
            loginSection
            UpdatesSettingsSection(model: model)
            displaySection
            Section("Completion alerts") {
                Toggle("Show a banner when a turn of 20 s or more finishes", isOn: Binding(
                    get: { model.alertsEnabled },
                    set: { model.setAlertsEnabled($0) }
                ))
            }
            Section("Plan limits") {
                Toggle("Show a ring on the notch from 70% used", isOn: Binding(
                    get: { model.showsLimitRing },
                    set: { model.showsLimitRing = $0 }
                ))
                Text("The Sessions tab lists your limits either way, and a banner still warns "
                    + "at 90%.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Shelf") {
                Picker("Clear unpinned shelves", selection: Binding(
                    get: { model.shelfLifetime },
                    set: { model.shelfLifetime = $0 }
                )) {
                    ForEach(ShelfLifetime.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Remove empty shelves", selection: Binding(
                    get: { model.removesEmptyShelves },
                    set: { model.removesEmptyShelves = $0 }
                )) {
                    Text("After 24 hours").tag(true)
                    Text("Only when I delete them").tag(false)
                }
                Text("The time starts again when files are added or a shelf is unpinned. "
                    + "Pinned shelves are never cleared, and clearing never touches your files.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Config file") {
                LabeledContent("Path") {
                    Text(NotchConfig.fileURL.path)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if let error = model.configError {
                    Text(error).foregroundStyle(Theme.statusDanger)
                }
                HStack {
                    Button("Open folder") { ConfigFolder.open() }
                    Button("Reload") { model.reloadConfig() }
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: appearsActive) { _, active in
            if active { loginItem.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(
            for: NSApplication.didChangeScreenParametersNotification
        )) { _ in
            displays = DisplayChoice.attached()
        }
    }

    private var displaySection: some View {
        Section("Display") {
            Picker("Show the notch on", selection: $display) {
                Text("Automatic").tag("")
                Text("All displays").tag(NotchPlacement.allDisplays)
                ForEach(displays) { Text($0.name).tag($0.id) }
                if !isAttached(display) {
                    Text("Disconnected display").tag(display)
                }
            }
            Text("Automatic uses the built-in display's notch, or the main display when there "
                + "is none. A display without a notch shows a pill in its menu bar. With All "
                + "displays, banners and the shortcut open on the display the pointer is on. "
                + "While the display you picked is disconnected, ShibaNotch falls back to "
                + "Automatic.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var loginSection: some View {
        Section("Startup") {
            Toggle("Open at login", isOn: Binding(
                get: { loginItem.isOn },
                set: { loginItem.setOn($0) }
            ))
            LabeledContent("Status", value: loginItem.statusText)
                .background(ThinScroller())
            if let error = loginItem.lastError {
                Text(error).foregroundStyle(Theme.statusDanger)
            }
            if !Self.isInstalled {
                // SMAppService registers whichever bundle is running, so a build/ copy would
                // tie the login item to a worktree that may be trashed later.
                Text("Running from \(Bundle.main.bundlePath). Move ShibaNotch to "
                    + "Applications and open it there before turning this on.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button("Open Login Items Settings…") { loginItem.openSystemSettings() }
        }
    }

    private func isAttached(_ choice: String) -> Bool {
        choice.isEmpty || choice == NotchPlacement.allDisplays
            || displays.contains { $0.id == choice }
    }

    static var isInstalled: Bool {
        let parent = Bundle.main.bundleURL.deletingLastPathComponent().lastPathComponent
        return parent == "Applications"
    }
}

/// One attached display in the picker, stored by the UUID that survives a replug.
struct DisplayChoice: Identifiable {
    let id: String
    let name: String

    @MainActor
    static func attached() -> [DisplayChoice] {
        NSScreen.screens.compactMap { screen in
            screen.displayUUID.map { DisplayChoice(id: $0, name: screen.localizedName) }
        }
    }
}
