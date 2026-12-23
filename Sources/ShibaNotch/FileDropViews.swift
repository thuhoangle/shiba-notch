import NotchCore
import SwiftUI
import UniformTypeIdentifiers

/// The page the notch opens on for a file drag: the shelf on top, the actions under it. Once
/// Convert or Resize is dropped on, it asks what to make.
struct FileDropView: View {
    let model: AppModel
    let drop: FileDrop

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let action = drop.choosing {
                FileActionChooser(model: model, action: action, files: drop.files)
            } else {
                if drop.offersShelf {
                    ShelfDropZones(model: model)
                    // Each chip takes files for its own shelf.
                    if model.shelves.shelves.count > 1 { ShelfChips(model: model) }
                }
                if drop.offersActions { FileActionZones(model: model, files: drop.files) }
            }
        }
    }
}

private struct FileActionZones: View {
    let model: AppModel
    let files: [URL]

    private static let columns = Array(
        repeating: GridItem(.flexible(), spacing: 8), count: 4)

    var body: some View {
        LazyVGrid(columns: Self.columns, spacing: 8) {
            ForEach(FileAction.allCases, id: \.self) { action in
                FileActionZone(model: model, action: action, isEnabled: action.accepts(files))
            }
        }
    }
}

private struct FileActionZone: View {
    let model: AppModel
    let action: FileAction
    let isEnabled: Bool
    @State private var isTargeted = false

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: action.symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isTargeted ? Theme.statusAttention : Theme.textSecondary)
            Text(action.title)
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, minHeight: 58)
        .background(ShelfDropOutline(isTargeted: isTargeted))
        .opacity(isEnabled ? 1 : 0.35)
        .contentShape(Rectangle())
        .onDrop(of: [.fileURL], delegate: FileActionDropDelegate(
            model: model, action: action, isEnabled: isEnabled, isTargeted: $isTargeted))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isEnabled ? action.title : "\(action.title), images only")
    }
}

/// The drop's files were read when the drag reached the notch, so this only names the action.
private struct FileActionDropDelegate: DropDelegate {
    let model: AppModel
    let action: FileAction
    let isEnabled: Bool
    @Binding var isTargeted: Bool

    func validateDrop(info: DropInfo) -> Bool {
        isEnabled && info.hasItemsConforming(to: [.fileURL])
    }

    func dropEntered(info: DropInfo) { isTargeted = isEnabled }

    func dropExited(info: DropInfo) { isTargeted = false }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: isEnabled ? .copy : .forbidden)
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        model.dropOnFileAction(action)
        return true
    }
}

private struct FileActionChooser: View {
    let model: AppModel
    let action: FileAction
    let files: [URL]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(question)
                .font(.system(size: 12, weight: .semibold))
            HStack(spacing: 6) {
                ForEach(action.choices, id: \.self) { choice in
                    Button(choice.title) { model.chooseFileAction(choice) }
                        .buttonStyle(ActionButtonStyle(fill: Theme.surfaceControl))
                }
                Spacer(minLength: 8)
                Button("Cancel") { model.cancelFileDrop() }
                    .buttonStyle(ActionButtonStyle(fill: Theme.surfaceNone))
            }
        }
        .padding(10)
        .background(CardBackground())
    }

    private var question: String {
        let naming = files.count == 1 ? files[0].lastPathComponent : "\(files.count) images"
        return action == .convert ? "Convert \(naming) to" : "Resize \(naming) to"
    }
}

/// Under every tab: the action at work with Cancel, then what it made with Show in Finder.
struct FileActionStatusView: View {
    let status: FileActionStatus
    let model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            if status.isWorking { ProgressView().controlSize(.small) }
            Text(verbatim: status.text)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if status.isWorking {
                    Button("Cancel") { model.cancelFileAction() }
                } else if !status.made.isEmpty {
                    Button("Show in Finder") { model.revealFileActionResults() }
                }
            }
            .buttonStyle(ActionButtonStyle(fill: Theme.surfaceControl))
            if !status.isWorking {
                DismissButton { model.fileActionStatus = nil }
                    .accessibilityLabel("Dismiss")
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .background(CardBackground())
        .onChange(of: status.id, initial: true) {
            AccessibilityNotification.Announcement(status.text).post()
        }
    }
}
