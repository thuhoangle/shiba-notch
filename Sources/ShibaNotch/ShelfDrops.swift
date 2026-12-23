import AppKit
import NotchCore
import SwiftUI
import UniformTypeIdentifiers

/// Where a drag over the panel would land.
enum ShelfDropTarget: Equatable {
    case active
    case newShelf
    /// A shelf's chip.
    case shelf(UUID)
}

extension NSPasteboard.PasteboardType {
    /// The shelf item a dragged file comes from, so a chip can tell a row from a Finder file.
    static let shelfItem = NSPasteboard.PasteboardType("dev.shiba.notch.shelf-item")
}

/// A shelf file on the drag pasteboard: what its URL writes, so other apps see a normal file,
/// plus the item's id.
final class ShelfItemWriter: NSObject, NSPasteboardWriting {
    private let url: NSURL
    private let id: UUID

    init(_ item: ShelfItem) {
        url = item.url as NSURL
        id = item.id
    }

    func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        url.writableTypes(for: pasteboard) + [.shelfItem]
    }

    func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        type == .shelfItem ? id.uuidString : url.pasteboardPropertyList(forType: type)
    }

    /// The shelf items in a pasteboard; none for files dragged from anywhere else.
    static func itemIDs(in pasteboard: NSPasteboard) -> Set<UUID> {
        Set((pasteboard.pasteboardItems ?? []).compactMap {
            $0.string(forType: .shelfItem).flatMap(UUID.init(uuidString:))
        })
    }
}

/// Files from outside land where they are dropped: a chip's shelf, a new one, or the active one.
/// Rows of a shelf can only be dropped on another shelf's chip, which moves them there.
struct ShelfDropDelegate: DropDelegate {
    let model: AppModel
    let target: ShelfDropTarget

    private var movingIDs: Set<UUID> {
        ShelfItemWriter.itemIDs(in: NSPasteboard(name: .drag))
    }

    /// Nil when the drag can't be dropped here.
    private func landing(for moving: Set<UUID>) -> ShelfDropTarget? {
        if moving.isEmpty { return target }
        guard case .shelf(let id) = target else { return nil }
        let shelf = model.shelves.shelves.first { $0.id == id }
        return moving.isSubset(of: (shelf?.items ?? []).map(\.id)) ? nil : target
    }

    func validateDrop(info: DropInfo) -> Bool {
        model.features.isOn(.shelf) && info.hasItemsConforming(to: [.fileURL])
            && landing(for: movingIDs) != nil
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard model.features.isOn(.shelf) else { return DropProposal(operation: .forbidden) }
        let moving = movingIDs
        guard let landing = landing(for: moving) else {
            return DropProposal(operation: .forbidden)
        }
        if model.shelfDropTarget != landing { model.shelfDropTarget = landing }
        return DropProposal(operation: moving.isEmpty ? .copy : .move)
    }

    func dropExited(info: DropInfo) {
        if model.shelfDropTarget == landing(for: movingIDs) { model.shelfDropTarget = nil }
    }

    func performDrop(info: DropInfo) -> Bool {
        let moving = movingIDs
        model.shelfDropTarget = nil
        guard let landing = landing(for: moving) else { return false }
        if !moving.isEmpty, case .shelf(let id) = landing {
            model.shelves.move(moving, to: id)
            return true
        }
        return model.dropOnShelf(info.itemProviders(for: [.fileURL]), target: landing)
    }
}

/// The shelf's half of the drop page while files are dragged onto the notch. Dropping anywhere
/// else on the panel does what the large zone does, so that one lights up then too.
struct ShelfDropZones: View {
    let model: AppModel

    private static let height: CGFloat = 52
    private static let spacing: CGFloat = 8

    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: Self.spacing) {
                zone(
                    .active, symbol: "tray.and.arrow.down", title: "Add to “\(model.shelf.name)”",
                    detail: activeCount)
                    .frame(width: (proxy.size.width - Self.spacing) * 2 / 3)
                zone(.newShelf, symbol: "plus", title: "New shelf", detail: nil)
            }
        }
        .frame(height: Self.height)
    }

    private var activeCount: String {
        let count = model.shelf.items.count
        if count == 0 { return "empty" }
        return count == 1 ? "1 file" : "\(count) files"
    }

    private func zone(
        _ target: ShelfDropTarget, symbol: String, title: String, detail: String?
    ) -> some View {
        let isTargeted = model.shelfDropTarget == target
        return HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isTargeted ? Theme.statusAttention : Theme.textSecondary)
            Text(verbatim: title)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.middle)
            if let detail {
                Text(detail)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ShelfDropOutline(isTargeted: isTargeted))
        .contentShape(Rectangle())
        .onDrop(of: [.fileURL], delegate: ShelfDropDelegate(model: model, target: target))
    }
}

/// The dashed card that marks a place to drop files, orange while a drag is over it.
struct ShelfDropOutline: View {
    let isTargeted: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        shape
            .fill(isTargeted ? Theme.statusAttention.opacity(0.12) : Theme.surfaceNone)
            .strokeBorder(
                isTargeted ? Theme.statusAttention : Theme.progressTrack,
                style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
    }
}
