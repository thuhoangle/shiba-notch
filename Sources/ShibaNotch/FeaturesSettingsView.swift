import NotchCore
import SwiftUI

/// Turns parts of the notch on and off. Inbox and Sessions always stay.
struct FeaturesSettingsView: View {
    let model: AppModel

    private static let tabs: [NotchFeature] = [.prs, .chat, .shelf, .cleaner, .simulator]
    private static let drops: [NotchFeature] = [.fileActions, .snapZones]

    var body: some View {
        Form {
            Section {
                ForEach(Self.tabs, id: \.self, content: toggle)
            } header: {
                Text("Tabs")
            } footer: {
                Text("Inbox and Sessions are always there. A tab you turn off keeps no "
                    + "data from you: PRs still put failing CI in Inbox, and files stay on "
                    + "their shelves.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Drag to the notch") {
                ForEach(Self.drops, id: \.self, content: toggle)
                if model.features.isOn(.snapZones) {
                    SnapAccessRow(model: model)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func toggle(_ feature: NotchFeature) -> some View {
        Toggle(isOn: Binding(
            get: { model.features.isOn(feature) },
            set: { model.setFeature(feature, on: $0) }
        )) {
            Label {
                Text(feature.title)
                Text(feature.detail)
            } icon: {
                if let symbol = feature.symbol {
                    Image(systemName: symbol)
                } else {
                    TablerIcon(glyph: .gitMerge, size: 20)
                }
            }
        }
    }
}
