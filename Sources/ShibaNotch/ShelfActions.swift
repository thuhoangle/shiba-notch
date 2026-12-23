import AppKit
import NotchCore
import SwiftUI

/// Send to, Share, AirDrop and Zip in the footer, then the image actions and a menu with Move to
/// Folder and Copy to Folder.
struct ShelfFooterActions: View {
    let model: AppModel

    var body: some View {
        ShelfFooterDivider()
        ShelfSendMenu(model: model)
        let available = model.availableShelfActions()
        ForEach([ShelfAction.share, .airDrop, .zip], id: \.self) { action in
            ShelfFooterButton(symbol: action.symbol, title: action.title) {
                model.runShelfAction(action)
            }
            .disabled(!available.contains(action))
            .background { if action == .share { ShelfShareAnchor(model: model) } }
        }
        ShelfFooterDivider()
        if model.features.isOn(.fileActions) {
            let imageActions = model.availableShelfFileActions()
            Menu {
                ShelfFileActionItems(model: model, actions: imageActions)
            } label: {
                ShelfFooterIcon(symbol: "wand.and.sparkles")
            }
            .menuStyle(.button)
            .buttonStyle(PressScaleStyle())
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(imageActions.isEmpty)
            .panelHint(imageActions.isEmpty ? "Image actions take images only" : "Image actions")
            .accessibilityLabel("Image actions")
        }
        Menu {
            ShelfActionItems(model: model, actions: [.moveToFolder, .copyToFolder])
        } label: {
            ShelfFooterIcon(symbol: "ellipsis")
        }
        .menuStyle(.button)
        .buttonStyle(PressScaleStyle())
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(available.isDisjoint(with: [.moveToFolder, .copyToFolder]))
        .panelHint("More")
        .accessibilityLabel("More")
    }
}

/// Actions in a menu. With `item` they work on that row, or on the selection the row is in.
struct ShelfActionItems: View {
    let model: AppModel
    var actions = ShelfAction.allCases
    var item: ShelfItem?

    var body: some View {
        let available = model.availableShelfActions(actions, from: item)
        ForEach(actions, id: \.self) { action in
            Button(action.title, systemImage: action.symbol) {
                model.runShelfAction(action, from: item)
            }
            .disabled(!available.contains(action))
        }
    }
}

/// Convert and Resize open their choices; the rest run at once. Results land next to the files.
struct ShelfFileActionItems: View {
    let model: AppModel
    let actions: [FileAction]
    var item: ShelfItem?

    var body: some View {
        ForEach(actions, id: \.self) { action in
            if action.choices.isEmpty {
                Button(action.title, systemImage: action.symbol) {
                    model.runShelfFileAction(action, choice: nil, from: item)
                }
            } else {
                Menu(action.title, systemImage: action.symbol) {
                    ForEach(action.choices, id: \.self) { choice in
                        Button(choice.title) {
                            model.runShelfFileAction(action, choice: choice, from: item)
                        }
                    }
                }
            }
        }
    }
}

/// Splits the footer's buttons into look, send and change.
struct ShelfFooterDivider: View {
    var body: some View {
        Theme.separator
            .frame(width: 1, height: 18)
            .padding(.horizontal, 3)
            .accessibilityHidden(true)
    }
}

struct ShelfFooterButton: View {
    let symbol: String
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { ShelfFooterIcon(symbol: symbol) }
            .buttonStyle(PressScaleStyle())
            .panelHint(title)
            .accessibilityLabel(title)
    }
}

/// Icons alone: with their names, the buttons do not fit on one line beside the stack.
struct ShelfFooterIcon: View {
    let symbol: String
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    private var isLit: Bool { isHovered && isEnabled }

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(isLit ? Theme.textPrimary : Theme.textSecondary)
            .opacity(isEnabled ? 1 : 0.4)
            .frame(width: 32, height: 36)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isLit ? Theme.surfaceHover : Theme.surfaceNone))
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
    }
}

/// The AppKit view the share picker points at.
private struct ShelfShareAnchor: NSViewRepresentable {
    let model: AppModel

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        model.shelfShareAnchor = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

/// Under the shelf while files are zipped, moved or copied.
struct ShelfJobView: View {
    let job: ShelfJob
    let model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.mini)
            Text(verbatim: job.text)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .panelHint(job.text)
            Button("Cancel") { model.cancelShelfJob() }
                .buttonStyle(ActionButtonStyle(fill: Theme.surfaceControl))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(CardBackground())
        .onChange(of: job.id, initial: true) {
            AccessibilityNotification.Announcement(job.text).post()
        }
    }
}
