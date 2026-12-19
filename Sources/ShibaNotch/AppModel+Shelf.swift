import AppKit
import NotchCore
import os
import UniformTypeIdentifiers

/// The last rename, kept so the notice under the list can put the old name back.
struct ShelfRenameUndo: Equatable {
    let id: UUID
    let from: URL
    let to: URL
}

/// One line under the shelf list: what just happened, or why it didn't.
struct ShelfNotice: Equatable, Identifiable {
    let id = UUID()
    let text: String
    var undo: ShelfRenameUndo?
}

extension AppModel {
    nonisolated private static let shelfLog = Logger(subsystem: "dev.shiba.notch", category: "shelf")

    /// The shelf in its chosen order.
    var shelfItems: [ShelfItem] {
        shelf.sorted { shelfFacts(for: $0) }
    }

    /// Read from disk each time, so a file renamed or deleted in Finder shows as it is now.
    func shelfFacts(for item: ShelfItem) -> ShelfFileFacts {
        #if DEBUG
        if let staged = stagedShelfFacts[item.id] { return staged }
        #endif
        let keys: Set<URLResourceKey> = [
            .localizedTypeDescriptionKey, .totalFileSizeKey, .fileSizeKey, .isDirectoryKey,
        ]
        guard let values = try? item.url.resourceValues(forKeys: keys) else { return .missing }
        let bytes = values.isDirectory == true ? nil : (values.totalFileSize ?? values.fileSize)
        return ShelfFileFacts(
            exists: true,
            kind: values.localizedTypeDescription ?? item.url.pathExtension.uppercased(),
            size: bytes.map(Int64.init))
    }

    func saveShelf() {
        do {
            try shelfStore.save(shelf)
        } catch {
            Self.shelfLog.error("could not save the shelf: \(error.localizedDescription)")
        }
    }

    func addToShelf(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let added = shelf.add(urls)
        if added.isEmpty {
            shelfNotice = ShelfNotice(
                text: urls.count == 1
                    ? "That file is already on the shelf." : "Those files are already on the shelf.")
        } else {
            shelfNotice = nil
        }
    }

    /// Files dropped anywhere on the open panel land on the shelf, and the panel shows it.
    /// Returns false when the drag holds no files, so the drop is refused.
    func dropOnShelf(_ providers: [NSItemProvider]) -> Bool {
        let files = providers.filter {
            $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        }
        guard !files.isEmpty else { return false }
        showShelfForDrop()
        Task {
            var urls: [URL] = []
            for provider in files {
                if let url = await Self.shelfFileURL(from: provider) { urls.append(url) }
            }
            addToShelf(urls)
        }
        return true
    }

    /// Shows the Shelf tab, leaving any pushed session or chat, so a drag lands on it.
    func showShelfForDrop() {
        selectedAgentID = nil
        selectedChatID = nil
        panelTab = .shelf
    }

    private static func shelfFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                continuation.resume(returning: url)
            }
        }
    }

    func removeFromShelf(_ ids: Set<UUID>) {
        shelf.remove(ids)
        shelfSelection.subtract(ids)
        if let renaming = shelfRenamingID, ids.contains(renaming) { shelfRenamingID = nil }
    }

    /// Takes every file off the shelf; the files themselves stay where they are.
    func clearShelf() {
        shelf.removeAll()
        shelfSelection = []
        shelfRenamingID = nil
        shelfNotice = nil
    }

    func toggleShelfSelection(_ id: UUID) {
        if shelfSelection.contains(id) {
            shelfSelection.remove(id)
        } else {
            shelfSelection.insert(id)
        }
    }

    var isWholeShelfSelected: Bool {
        !shelf.isEmpty && shelf.items.allSatisfy { shelfSelection.contains($0.id) }
    }

    func toggleSelectWholeShelf() {
        shelfSelection = isWholeShelfSelected ? [] : Set(shelf.items.map(\.id))
    }

    /// What the stack at the bottom drags: the selection if there is one, else the whole shelf,
    /// in the shown order and without files that are gone. A selection of only missing files
    /// drags nothing, never the files the user left unselected.
    var shelfDragItems: [ShelfItem] {
        let shown = shelfItems.filter { shelfFacts(for: $0).exists }
        guard !shelfSelection.isEmpty else { return shown }
        return shown.filter { shelfSelection.contains($0.id) }
    }

    /// Dragging a selected row drags the whole selection; an unselected row goes alone.
    func shelfDragURLs(from item: ShelfItem) -> [URL] {
        guard shelfFacts(for: item).exists else { return [] }
        guard shelfSelection.contains(item.id) else { return [item.url] }
        return shelfDragItems.map(\.url)
    }

    /// Quick Look over the files still on disk, starting at `item`; the arrow keys move along
    /// the shelf. The notch stays pinned while the preview is up.
    func previewShelf(startingAt item: ShelfItem?) {
        let present = shelfItems.filter { FileManager.default.fileExists(atPath: $0.url.path) }
        guard !present.isEmpty else { return }
        let start = item.flatMap { item in present.firstIndex { $0.id == item.id } }
        if let item, start == nil {
            shelfNotice = ShelfNotice(text: "\(item.name) is no longer at \(item.folder()).")
            return
        }
        onPinForTyping?()
        rememberFrontApp()
        QuickLookPreview.shared.show(present.map(\.url), at: start ?? 0)
    }

    func revealShelfItem(_ item: ShelfItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    /// The name field takes typing, so the panel is pinned while it is open.
    func beginRenamingShelfItem(_ id: UUID) {
        onPinForTyping?()
        shelfRenamingID = id
    }

    /// Renames the file on disk, in its own folder, and keeps it on the shelf under the new
    /// name. The notice offers Undo.
    func renameShelfItem(_ id: UUID, to newName: String) {
        shelfRenamingID = nil
        guard let item = shelf.items.first(where: { $0.id == id }) else { return }
        let source = item.url
        let result = ShelfRename.destination(for: source, newName: newName) { target in
            FileManager.default.fileExists(atPath: target.path)
                && !Self.isSameFile(target, source)
        }
        switch result {
        case .failure(let problem):
            shelfNotice = ShelfNotice(text: problem.message)
        case .success(let target):
            guard target != item.url else { return }
            do {
                try Self.moveFile(from: item.url, to: target)
                shelf.move(id, to: target)
                shelfNotice = ShelfNotice(
                    text: "Renamed to “\(target.lastPathComponent)”.",
                    undo: ShelfRenameUndo(id: id, from: item.url, to: target))
            } catch {
                shelfNotice = ShelfNotice(
                    text: "Couldn't rename \(item.name): \(error.localizedDescription)")
            }
        }
    }

    func undoShelfRename(_ undo: ShelfRenameUndo) {
        do {
            try Self.moveFile(from: undo.to, to: undo.from)
            shelf.move(undo.id, to: undo.from)
            shelfNotice = ShelfNotice(text: "Renamed back to “\(undo.from.lastPathComponent)”.")
        } catch {
            shelfNotice = ShelfNotice(
                text: "Couldn't undo the rename: \(error.localizedDescription)")
        }
    }

    /// On a case-insensitive disk a name that differs only in case still finds the file
    /// itself; the file system's identifier tells it apart from a different file.
    private static func isSameFile(_ a: URL, _ b: URL) -> Bool {
        let key: Set<URLResourceKey> = [.fileResourceIdentifierKey]
        guard let first = try? a.resourceValues(forKeys: key).fileResourceIdentifier,
              let second = try? b.resourceValues(forKeys: key).fileResourceIdentifier
        else { return false }
        return first.isEqual(second)
    }

    /// A change of case alone goes through a temporary name: on a case-insensitive disk the
    /// target "already exists", and FileManager refuses the move. If the second step fails,
    /// the file goes back to its old name rather than staying hidden under the temporary one.
    private static func moveFile(from source: URL, to target: URL) throws {
        let fileManager = FileManager.default
        guard source.path.lowercased() == target.path.lowercased() else {
            try fileManager.moveItem(at: source, to: target)
            return
        }
        let temporary = source.deletingLastPathComponent()
            .appendingPathComponent(".shiba-rename-\(UUID().uuidString)")
        try fileManager.moveItem(at: source, to: temporary)
        do {
            try fileManager.moveItem(at: temporary, to: target)
        } catch {
            try? fileManager.moveItem(at: temporary, to: source)
            throw error
        }
    }
}
