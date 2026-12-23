import NotchCore
import SwiftUI

struct UpdatesSettingsSection: View {
    let model: AppModel
    @State private var checksAutomatically = true
    @State private var installsAutomatically = false

    var body: some View {
        Section("Updates") {
            LabeledContent("Version", value: model.appVersion)
            if let updater = model.updater {
                Toggle("Check for updates automatically", isOn: $checksAutomatically)
                    .onAppear { checksAutomatically = updater.checksAutomatically }
                    .onChange(of: checksAutomatically) { _, on in
                        updater.checksAutomatically = on
                    }
                Toggle("Install updates automatically", isOn: $installsAutomatically)
                    .disabled(!checksAutomatically)
                    .onAppear { installsAutomatically = updater.installsAutomatically }
                    .onChange(of: installsAutomatically) { _, on in
                        updater.installsAutomatically = on
                    }
                status(updater)
            } else if !GeneralSettingsView.isInstalled {
                Text("Running from \(Bundle.main.bundlePath). Move ShibaNotch to "
                    + "Applications and open it there to get updates.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func status(_ updater: AppUpdater) -> some View {
        LabeledContent {
            switch model.update {
            case .available:
                Button("Update", action: model.installUpdate).buttonStyle(.borderedProminent)
            case .failed(version: .some, _):
                Button("Try Again", action: model.installUpdate)
            case .downloading:
                Button("Cancel", action: model.cancelUpdate)
            case .waiting:
                Button("Restart Now", action: model.restartForUpdate)
            case .idle, .checking, .upToDate, .installing, .failed:
                Button("Check for Updates", action: updater.check)
                    .disabled(model.update.isBusy)
            }
        } label: {
            Text(model.update.title)
            if let detail = model.update.detail(current: model.appVersion) ?? checked(updater) {
                Text(detail)
            }
        }
    }

    private func checked(_ updater: AppUpdater) -> String? {
        guard !model.update.isBusy, let date = updater.lastCheck else { return nil }
        return "Checked \(date.formatted(.relative(presentation: .named)))"
    }
}
