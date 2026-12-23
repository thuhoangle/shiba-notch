import AppKit
import NotchCore
import SwiftUI
import UniformTypeIdentifiers

/// The Shelf tab: files gathered from anywhere, to look at, rename, sort and then drag out
/// together. The stack that drags them out sits in the panel's pinned footer (`ShelfFooter`).
struct ShelfSection: View {
    let model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let rowTransition = AnyTransition.asymmetric(
        insertion: .opacity,
        removal: .opacity.combined(with: .offset(y: -4)).animation(.strongEaseOut(0.14))
    )

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ShelfChips(model: model)
            if model.shelf.isEmpty {
                ShelfEmptyState(isTargeted: showsDropOutline)
            } else {
                header
                VStack(spacing: 2) {
                    ForEach(model.shelfItems) { item in
                        ShelfRow(model: model, item: item, facts: model.shelfFacts(for: item))
                            .transition(reduceMotion ? .opacity : Self.rowTransition)
                    }
                }
                .animation(
                    reduceMotion ? nil : .strongEaseOut(0.2), value: model.shelfItems.map(\.id))
                // A new identity per shelf: switching swaps the rows at once, with no fade.
                .id(model.shelf.id)
            }
        }
        .overlay {
            if showsDropOutline && !model.shelf.isEmpty {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Theme.statusAttention, lineWidth: 1.5)
                    .padding(-6)
                    .allowsHitTesting(false)
            }
        }
    }

    private var showsDropOutline: Bool {
        model.shelfDropTarget == .active
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(verbatim: summary)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
            Spacer(minLength: 8)
            sortMenu
            Button {
                model.toggleSelectWholeShelf()
            } label: {
                // The wider label holds the width, so the sort menu beside it never moves.
                Text("Select All").hidden()
                    .overlay(alignment: .trailing) {
                        Text(model.isWholeShelfSelected ? "Deselect" : "Select All").fixedSize()
                    }
            }
            .buttonStyle(ShelfTextButtonStyle())
            Button("Clear") { model.clearShelf() }
                .buttonStyle(ShelfTextButtonStyle())
                .panelHint("Take every file off the shelf. The files stay where they are.")
        }
        .padding(.horizontal, 8)
    }

    /// "Pinned" or "Clears in 24 h"; nil when auto-clear is off.
    private var lifetime: String? {
        if model.shelf.pinned { return "Pinned" }
        guard let date = model.shelfClearDate(model.shelf) else { return nil }
        let minutes = max(1, Int((date.timeIntervalSinceNow / 60).rounded(.up)))
        if minutes < 60 { return "Clears in \(minutes) min" }
        let hours = Int((Double(minutes) / 60).rounded())
        return hours <= 48 ? "Clears in \(hours) h" : "Clears in \(hours / 24) days"
    }

    /// "Pinned · 5 files from 3 folders · 54.7 MB"; the size counts only files it could read.
    private var summary: String {
        let items = model.shelf.items
        let folders = Set(items.map { $0.url.deletingLastPathComponent().path }).count
        let files = items.count == 1 ? "1 file" : "\(items.count) files"
        let from = folders == 1 ? "1 folder" : "\(folders) folders"
        let bytes = items.compactMap { model.shelfFacts(for: $0).size }.reduce(0, +)
        let size = bytes > 0
            ? " · " + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) : ""
        let life = lifetime.map { "\($0) · " } ?? ""
        return "\(life)\(files) from \(from)\(size)"
    }

    private var sortMenu: some View {
        Menu {
            ForEach(ShelfSort.allCases, id: \.self) { sort in
                Button {
                    model.shelves.setSort(sort, model.shelf.id)
                } label: {
                    if model.shelf.sort == sort {
                        Label(sort.title, systemImage: "checkmark")
                    } else {
                        Text(sort.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.up.arrow.down").font(.system(size: 9, weight: .semibold))
                Text(model.shelf.sort.title)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Theme.textSecondary)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Sort by \(model.shelf.sort.title)")
    }
}

/// One file: click to select, hover for Quick Look, Rename and Remove. An unselected row drags
/// its own file out, a selected one the whole selection.
private struct ShelfRow: View {
    let model: AppModel
    let item: ShelfItem
    let facts: ShelfFileFacts
    @State private var isHovered = false

    /// Shared by the label and the name field, so opening Rename moves no row.
    static let contentHeight: CGFloat = 32

    private var isSelected: Bool { model.shelfSelection.contains(item.id) }
    private var isRenaming: Bool { model.shelfRenamingID == item.id }

    var body: some View {
        HStack(spacing: 10) {
            if isRenaming {
                HStack(spacing: 10) {
                    ShelfThumbnail(url: item.url, side: 32)
                    ShelfRenameField(model: model, item: item)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                // The AppKit source, not SwiftUI's onDrag: it offers copy only, so Finder
                // never moves the file off its folder, and a selected row drags the selection.
                label
                    .overlay {
                        ShelfDragSource(
                            items: { model.shelfDragItems(from: item) },
                            onClick: { model.toggleShelfSelection(item.id) })
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(spokenLabel)
                    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                    .accessibilityHint("Selects the file. Drag to copy it out of the shelf.")
                    .accessibilityAction { model.toggleShelfSelection(item.id) }
                    // The buttons beside it are hidden from VoiceOver until the row is hovered.
                    .accessibilityActions {
                        if facts.exists {
                            Button("Quick Look") { model.previewShelf(startingAt: item) }
                            Button("Rename") { model.beginRenamingShelfItem(item.id) }
                        }
                        Button("Remove from Shelf") { model.removeFromShelf([item.id]) }
                    }
                    .panelHint(item.url.path)
            }
            if let size = facts.size {
                Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize()
            }
            actions
                .opacity(isHovered || isSelected || isRenaming ? 1 : 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(fill))
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("Quick Look") { model.previewShelf(startingAt: item) }
            Button("Show in Finder") { model.revealShelfItem(item) }
            Button("Rename…") { model.beginRenamingShelfItem(item.id) }
            if model.shelves.shelves.count > 1 {
                Menu("Move to") {
                    ForEach(model.shelves.shelves.filter { $0.id != model.shelf.id }) { shelf in
                        Button(shelf.name) { model.moveToShelf(shelf.id, from: item) }
                    }
                }
            }
            Divider()
            ShelfSendSubmenu(model: model, item: item)
            ShelfActionItems(model: model, item: item)
            let imageActions = model.availableShelfFileActions(from: item)
            if !imageActions.isEmpty {
                Menu("Image Actions") {
                    ShelfFileActionItems(model: model, actions: imageActions, item: item)
                }
            }
            Divider()
            Button("Remove from Shelf") { model.removeFromShelf([item.id]) }
        }
    }

    private var fill: Color {
        if isSelected { return Theme.statusWorking.opacity(0.22) }
        return isHovered ? Theme.surfaceTabHover : Theme.surfaceNone
    }

    private var label: some View {
        HStack(spacing: 10) {
            ShelfThumbnail(url: item.url, side: 32)
                .opacity(facts.exists ? 1 : 0.4)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.name)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(facts.exists ? Theme.textPrimary : Theme.textTertiary)
                    .strikethrough(!facts.exists)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: facts.exists ? item.folder() : "Missing from \(item.folder())")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: Self.contentHeight)
        .contentShape(Rectangle())
    }

    private var actions: some View {
        HStack(spacing: 0) {
            ShelfIconButton(symbol: "eye", hint: "Quick Look", label: "Quick Look \(item.name)") {
                model.previewShelf(startingAt: item)
            }
            .disabled(!facts.exists)
            ShelfIconButton(symbol: "pencil", hint: "Rename", label: "Rename \(item.name)") {
                model.beginRenamingShelfItem(item.id)
            }
            .disabled(!facts.exists || isRenaming)
            ShelfIconButton(
                symbol: "xmark", hint: "Remove from Shelf",
                label: "Remove \(item.name) from the shelf"
            ) {
                model.removeFromShelf([item.id])
            }
        }
    }

    private var spokenLabel: String {
        var parts = [item.name, facts.exists ? item.folder() : "missing"]
        if let size = facts.size {
            parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }
        return parts.joined(separator: ", ")
    }
}

/// Finder-style name field: Return renames the file on disk, Escape keeps the old name.
private struct ShelfRenameField: View {
    let model: AppModel
    let item: ShelfItem
    @State private var draft: String
    @FocusState private var focused: Bool

    init(model: AppModel, item: ShelfItem) {
        self.model = model
        self.item = item
        _draft = State(initialValue: item.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            TextField("Name", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.surfaceCode))
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(Theme.statusWorking, lineWidth: 1.5))
                .focused($focused)
                .onSubmit { model.renameShelfItem(item.id, to: draft) }
                .onExitCommand { model.shelfRenamingID = nil }
                .accessibilityLabel("New name for \(item.name)")
            Text("Return renames the file on disk · Esc cancels")
                .font(.system(size: 10))
                .foregroundStyle(Theme.textTertiary)
        }
        .frame(height: ShelfRow.contentHeight)
        .task { focused = true }
    }
}

/// Image files show a picture of themselves; everything else the icon Finder shows.
struct ShelfThumbnail: View {
    let url: URL
    let side: CGFloat

    private var type: UTType? { UTType(filenameExtension: url.pathExtension) }
    private var exists: Bool { FileManager.default.fileExists(atPath: url.path) }
    private var isImage: Bool { type?.conforms(to: .image) == true }

    /// A file that is gone still gets the icon of its kind, from its extension.
    private var icon: NSImage {
        exists
            ? NSWorkspace.shared.icon(forFile: url.path)
            : NSWorkspace.shared.icon(for: type ?? .data)
    }

    var body: some View {
        Group {
            if isImage, exists {
                let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
                CaptureThumbnail(file: url, longestSide: side * 2)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: side - 4, height: side - 8)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(Theme.imageOutline, lineWidth: 1))
            } else {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.medium)
                    .aspectRatio(contentMode: .fit)
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

private struct ShelfIconButton: View {
    let symbol: String
    let hint: String
    let label: String
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isHovered ? Theme.textPrimary : Theme.textSecondary)
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isHovered ? Theme.surfaceControl : Theme.surfaceNone))
                .contentShape(Rectangle())
                .opacity(isEnabled ? 1 : 0.4)
        }
        .buttonStyle(PressScaleStyle())
        .onHover { isHovered = $0 }
        .panelHint(hint)
        .accessibilityLabel(label)
    }
}

private struct ShelfTextButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ShelfTextButtonBody(configuration: configuration)
    }
}

private struct ShelfTextButtonBody: View {
    let configuration: ButtonStyle.Configuration
    @State private var isHovered = false

    var body: some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(
                isHovered || configuration.isPressed ? Theme.textPrimary : Theme.textSecondary)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .padding(.vertical, -6)
    }
}

private struct ShelfEmptyState: View {
    let isTargeted: Bool

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "tray.and.arrow.down")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(isTargeted ? Theme.statusAttention : Theme.textSecondary)
            Text(isTargeted ? "Drop to add to the shelf" : "Nothing on this shelf yet")
                .font(.system(size: 12, weight: .semibold))
            Text("Drag files from anywhere onto the notch to collect them here, then drag them "
                + "all out at once.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .background(ShelfDropOutline(isTargeted: isTargeted))
    }
}

struct ShelfNoticeView: View {
    let notice: ShelfNotice
    let model: AppModel
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(verbatim: notice.text)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if let undo = notice.undo {
                    Button("Undo") { model.undoShelf(undo) }
                        .disabled(undo.movesFiles && model.shelfJob != nil)
                }
                if let question = notice.question {
                    Button("Skip") { model.answerShelfQuestion(question, .skip) }
                        .disabled(model.shelfJob != nil)
                    Button("Keep Both") { model.answerShelfQuestion(question, .keepBoth) }
                        .disabled(model.shelfJob != nil)
                }
            }
            .buttonStyle(ActionButtonStyle(fill: Theme.surfaceControl))
            DismissButton(action: onDismiss)
                .accessibilityLabel("Dismiss")
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .background(CardBackground())
        .onChange(of: notice.id, initial: true) {
            AccessibilityNotification.Announcement(notice.text).post()
        }
    }
}

/// Pinned under the list: the stack that drags the selection, or every file, out in one go,
/// then actions on the same files.
struct ShelfFooter: View {
    let model: AppModel

    private var dragItems: [ShelfItem] { model.shelfDragItems }
    private var hasSelection: Bool { !model.shelfSelection.isEmpty }

    var body: some View {
        HStack(spacing: 2) {
            dragStack
                .disabled(dragItems.isEmpty)
                .opacity(dragItems.isEmpty ? 0.4 : 1)
            Spacer(minLength: 8)
            // First, so the buttons that are always here never move when it appears.
            if hasSelection {
                ShelfFooterButton(symbol: "xmark.circle", title: "Remove from Shelf") {
                    model.removeFromShelf(model.shelfSelection)
                }
            }
            Group {
                ShelfFooterButton(symbol: "eye", title: "Quick Look") {
                    model.previewShelf(startingAt: dragItems.first)
                }
                ShelfFooterButton(symbol: "folder", title: "Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting(dragItems.map(\.url))
                }
            }
            .disabled(dragItems.isEmpty)
            ShelfFooterActions(model: model)
        }
        .padding(.top, 10)
        .overlay(alignment: .top) { Theme.separator.frame(height: 1) }
    }

    private var title: String {
        let count = dragItems.count
        if count == 0 { return "Nothing to drag" }
        if hasSelection { return "Drag \(count) selected" }
        return count == 1 ? "Drag 1 file" : "Drag \(count) files"
    }

    private var dragStack: some View {
        HStack(spacing: 10) {
            ZStack(alignment: .leading) {
                ForEach(Array(dragItems.prefix(3).enumerated()), id: \.element.id) { index, item in
                    ShelfThumbnail(url: item.url, side: 28)
                        .rotationEffect(.degrees(Double(index - 1) * 8))
                        .offset(x: CGFloat(index) * 8)
                }
            }
            .frame(width: 46, height: 34, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Theme.statusAttention)
                Text(dragItems.isEmpty ? "Not on disk anymore" : "into any app at once")
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 48)
        .background {
            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            shape.fill(Theme.statusAttention.opacity(0.14))
            shape.strokeBorder(Theme.statusAttention.opacity(0.55), lineWidth: 1.5)
        }
        .overlay {
            ShelfDragSource(
                items: { model.shelfDragItems },
                onClick: { model.previewShelf(startingAt: model.shelfDragItems.first) })
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Quick Look") {
            model.previewShelf(startingAt: model.shelfDragItems.first)
        }
    }
}

/// An AppKit drag source over a row or the footer's stack. SwiftUI's `onDrag` carries one
/// item and lets Finder move it; this starts one copy-only drag session with every file,
/// which apps receive as a single multi-file drop. A click without a drag runs `onClick`.
private struct ShelfDragSource: NSViewRepresentable {
    let items: @MainActor () -> [ShelfItem]
    let onClick: @MainActor () -> Void

    func makeNSView(context: Context) -> ShelfDragSourceView {
        let view = ShelfDragSourceView()
        view.items = items
        view.onClick = onClick
        return view
    }

    func updateNSView(_ view: ShelfDragSourceView, context: Context) {
        view.items = items
        view.onClick = onClick
    }
}

final class ShelfDragSourceView: NSView, NSDraggingSource {
    var items: @MainActor () -> [ShelfItem] = { [] }
    var onClick: @MainActor () -> Void = {}
    private var mouseDownEvent: NSEvent?

    private static let iconSide: CGFloat = 48

    /// The panel is never key on hover, so the first click must start the drag.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down = mouseDownEvent else { return }
        mouseDownEvent = nil
        let files = items()
        guard !files.isEmpty else { return }
        let origin = convert(down.locationInWindow, from: nil)
        let side = Self.iconSide
        let draggingItems = files.enumerated().map { index, file in
            let item = NSDraggingItem(pasteboardWriter: ShelfItemWriter(file))
            let step = CGFloat(min(index, 4)) * 4
            let frame = NSRect(
                x: origin.x - side / 2 + step, y: origin.y - side / 2 - step,
                width: side, height: side)
            item.setDraggingFrame(frame, contents: NSWorkspace.shared.icon(forFile: file.url.path))
            return item
        }
        let session = beginDraggingSession(with: draggingItems, event: down, source: self)
        session.draggingFormation = .stack
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    override func mouseUp(with event: NSEvent) {
        if mouseDownEvent != nil { onClick() }
        mouseDownEvent = nil
    }

    /// Other apps only get to copy: the files stay where they are and stay on the shelf. Inside
    /// the notch the drag moves rows between shelves (`ShelfDropDelegate`).
    func draggingSession(
        _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        context == .outsideApplication ? .copy : .move
    }
}
