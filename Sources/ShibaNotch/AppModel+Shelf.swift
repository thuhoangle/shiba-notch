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

enum ShelfUndo: Equatable {
    case rename(ShelfRenameUndo)
    /// The shelf as it was before files were taken off.
    case removal(Shelf)
    case move([ShelfMove])

    var movesFiles: Bool {
        if case .move = self { true } else { false }
    }
}

/// Files whose names are taken in the folder they were sent to: keep both, or skip them?
struct ShelfTakenQuestion: Equatable {
    let transfer: ShelfTransfer
    let note: String?
}

/// One line pinned under the shelf: what just happened, or why it didn't.
struct ShelfNotice: Equatable, Identifiable {
    let id = UUID()
    let text: String
    var undo: ShelfUndo?
    var question: ShelfTakenQuestion?
}

extension AppModel {
    nonisolated private static let shelfLog = Logger(
        subsystem: "dev.shiba.notch", category: "shelf")

    /// The shelf on screen.
    var shelf: Shelf { shelves.active }

    /// The active shelf in its chosen order.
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

    /// Saves the board, lets go of the app's own files no shelf lists any more, and drops a
    /// selection or an open name field whose row left the screen.
    func shelvesChanged(from old: ShelfBoard) {
        do {
            try shelfStore.save(shelves)
        } catch {
            Self.shelfLog.error("could not save the shelves: \(error.localizedDescription)")
        }
        let dropped = shelfStore.dropped(from: old, to: shelves)
        unlistedOwnFiles += dropped
        deleteUnlistedOwnFiles()
        noteKeptFiles(dropped.filter(unlistedOwnFiles.contains))
        let shown = Set(shelf.items.map(\.id))
        if !shelfSelection.isSubset(of: shown) { shelfSelection.formIntersection(shown) }
        if let renaming = shelfRenamingID, !shown.contains(renaming) { shelfRenamingID = nil }
    }

    /// Nil makes a new shelf for the files. A shelf deleted while they loaded is replaced by the
    /// active one.
    func addToShelf(_ urls: [URL], shelfID: UUID?) {
        guard !urls.isEmpty else { return }
        var board = shelves
        let added = board.add(
            urls, to: shelfID.map(board.landingID) ?? board.addShelf())
        shelves = board
        if added.isEmpty {
            showShelfNews(ShelfNotice(
                text: urls.count == 1
                    ? "That file is already on the shelf."
                    : "Those files are already on the shelf."))
        } else {
            showShelfNews(nil)
        }
    }

    /// Files dropped anywhere on the open panel land on a shelf, and the panel shows its tab.
    /// Returns false when the drag holds no files, so the drop is refused.
    func dropOnShelf(_ providers: [NSItemProvider], target: ShelfDropTarget) -> Bool {
        let files = providers.filter {
            $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        }
        guard !files.isEmpty else { return false }
        showShelfForDrop()
        fileDrop = nil
        // Read now: the files load in the background, and the user may switch shelves meanwhile.
        let shelfID: UUID? = switch target {
        case .active: shelves.activeID
        case .newShelf: nil
        case .shelf(let id): id
        }
        Task {
            var urls: [URL] = []
            for provider in files {
                if let url = await Self.shelfFileURL(from: provider) { urls.append(url) }
            }
            addToShelf(urls, shelfID: shelfID)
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

    /// Takes rows off the active shelf; the files themselves stay where they are.
    func removeFromShelf(_ ids: Set<UUID>) {
        let count = shelf.items.count { ids.contains($0.id) }
        guard count > 0 else { return }
        // Before the removal, so the app's own files are not deleted while Undo can restore them.
        shelfNotice = ShelfNotice(
            text: count == 1
                ? "Took 1 file off the shelf." : "Took \(count) files off the shelf.",
            undo: .removal(shelf))
        shelves.remove(ids)
    }

    func shelfClearDate(_ shelf: Shelf) -> Date? {
        shelf.clearDate(lifetime: shelfLifetime.interval, emptyLifetime: emptyShelfLifetime)
    }

    private var emptyShelfLifetime: TimeInterval? {
        removesEmptyShelves ? ShelfLifetime.day.interval : nil
    }

    /// Runs when the panel opens and once a minute; changes nothing unless a shelf is due.
    func clearExpiredShelves(now: Date = Date()) {
        let lifetime = shelfLifetime.interval
        guard !shelves.expired(
            now: now, lifetime: lifetime, emptyLifetime: emptyShelfLifetime).isEmpty
        else { return }
        shelves.clearExpired(now: now, lifetime: lifetime, emptyLifetime: emptyShelfLifetime)
    }

    func restartExpiredShelves(now: Date = Date()) {
        shelves.restartExpired(
            now: now, lifetime: shelfLifetime.interval, emptyLifetime: emptyShelfLifetime)
    }

    func clearShelf() {
        removeFromShelf(Set(shelf.items.map(\.id)))
    }

    func loadShelves() {
        do {
            shelves = try shelfStore.load()
            removeLeftoverFiles()
        } catch {
            Self.shelfLog.error("could not read the saved shelves: \(error)")
            do {
                guard let kept = try shelfStore.setAsideUnreadable() else { return }
                shelfNotice = ShelfNotice(
                    text: "Couldn't read your saved shelves. The list is kept as "
                        + "“\(kept.lastPathComponent)”.")
            } catch {
                Self.shelfLog.error("could not set the saved shelves aside: \(error)")
                shelfNotice = ShelfNotice(
                    text: "Couldn't read your saved shelves, so changes won't be saved until "
                        + "the app restarts.")
            }
        }
    }

    /// Files a reply still held when the app last quit. Only after the shelves loaded: with none,
    /// every file would look left over.
    private func removeLeftoverFiles() {
        let store = shelfStore
        let items = shelves.items
        let cutoff = Date().addingTimeInterval(-Self.attachmentLifetime)
        Task.detached(priority: .utility) {
            do {
                try store.removeLeftovers(listed: items, olderThan: cutoff)
            } catch {
                Self.shelfLog.error("could not delete leftover shelf files: \(error)")
            }
        }
    }

    private func noteKeptFiles(_ files: [URL]) {
        for file in files {
            do {
                try shelfStore.noteKept(file)
            } catch {
                Self.shelfLog.error("could not mark a kept shelf file: \(error)")
            }
        }
    }

    func undoShelf(_ undo: ShelfUndo) {
        switch undo {
        case .rename(let rename):
            undoShelfRename(rename)
        case .removal(let previous):
            shelves.restore(previous)
            shelfNotice = nil
        case .move(let moves):
            undoShelfMove(moves)
        }
    }

    /// Deletes the app's own files that left every shelf, except those the notice's Undo
    /// can still put back and those an action is working on.
    func deleteUnlistedOwnFiles() {
        unlistedOwnFiles = ShelfOwnFiles.files(
            unlistedOwnFiles, notIn: shelves.items)
        guard !unlistedOwnFiles.isEmpty else { return }
        var restorable: [ShelfItem] = []
        if case .removal(let shelf) = shelfNotice?.undo { restorable = shelf.items }
        let inUse = Set(shelfFilesInUse.map(\.standardizedFileURL.path))
        for file in ShelfOwnFiles.files(unlistedOwnFiles, notIn: restorable)
        where !inUse.contains(file.standardizedFileURL.path) {
            unlistedOwnFiles.removeAll { $0 == file }
            do {
                try shelfStore.delete(file)
            } catch {
                Self.shelfLog.error("could not delete a file made for the shelf: \(error)")
            }
        }
    }

    /// Makes a shelf from what is copied: files stay where they are, an image or text is written
    /// to a file of its own first.
    func addShelfFromClipboard() {
        do {
            guard let files = try clipboardFiles() else { return }
            var board = shelves
            board.add(files, to: board.addShelf(named: "Clipboard"))
            shelves = board
            showShelfNews(nil)
        } catch {
            showShelfNews(ShelfNotice(
                text: "Couldn't save what is copied: \(error.localizedDescription)"))
        }
    }

    /// Nil, with a notice, when nothing copied can go on a shelf.
    private func clipboardFiles() throws -> [URL]? {
        let pasteboard = NSPasteboard.general
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let content = ShelfClipboard.content(
            types: Set((pasteboard.types ?? []).map(\.rawValue)),
            files: pasteboard.readObjects(forClasses: [NSURL.self], options: options)
                as? [URL] ?? [],
            text: pasteboard.string(forType: .string),
            image: { Self.pngData(in: pasteboard) })
        let clipboard = shelfStore.clipboard
        switch content {
        case .files(let urls):
            return urls
        case .text(let text):
            return [try clipboard.save(
                Data(text.utf8), name: "Copied text.txt")]
        case .image(let png):
            return [try clipboard.save(png, name: "Copied image.png")]
        case .concealed:
            showShelfNews(ShelfNotice(
                text: "What is copied is marked as a password, so it was not saved."))
        case .nothing:
            showShelfNews(ShelfNotice(
                text: "Nothing to add. Copy files, an image or text first."))
        }
        return nil
    }

    private static func pngData(in pasteboard: NSPasteboard) -> Data? {
        if let png = pasteboard.data(forType: .png) { return png }
        guard let tiff = pasteboard.data(forType: .tiff) else { return nil }
        return NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
    }

    /// The name field takes typing, so the panel is pinned while it is open.
    func beginRenamingShelf(_ id: UUID) {
        onPinForTyping?()
        shelfRenamingShelfID = id
    }

    func renameShelf(_ id: UUID, to name: String) {
        shelfRenamingShelfID = nil
        shelves.rename(id, to: name)
    }

    /// Takes the shelf and its list away; the files themselves stay where they are.
    func deleteShelf(_ id: UUID) {
        guard let deleted = shelves.shelves.first(where: { $0.id == id }) else { return }
        // Before the deletion, as in `removeFromShelf`.
        if deleted.isEmpty {
            showShelfNews(nil)
        } else {
            shelfNotice = ShelfNotice(
                text: "Deleted “\(deleted.name)”.", undo: .removal(deleted))
        }
        shelves.delete(id)
    }

    /// The selection when `item` is part of it, as when dragging.
    func moveToShelf(_ target: UUID, from item: ShelfItem) {
        let ids = shelfSelection.contains(item.id) ? shelfSelection : [item.id]
        shelves.move(ids, to: target)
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
    func shelfDragItems(from item: ShelfItem) -> [ShelfItem] {
        guard shelfFacts(for: item).exists else { return [] }
        return shelfSelection.contains(item.id) ? shelfDragItems : [item]
    }

    /// Quick Look over the files still on disk, starting at `item`; the arrow keys move along
    /// the shelf. The notch stays pinned while the preview is up.
    func previewShelf(startingAt item: ShelfItem?) {
        let present = shelfItems.filter { FileManager.default.fileExists(atPath: $0.url.path) }
        guard !present.isEmpty else { return }
        let start = item.flatMap { item in present.firstIndex { $0.id == item.id } }
        if let item, start == nil {
            showShelfNews(
                ShelfNotice(text: "\(item.name) is no longer at \(item.folder())."))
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
    /// name. The notice offers Undo. A name that can't be used leaves the field open to fix it.
    func renameShelfItem(_ id: UUID, to newName: String) {
        guard let item = shelf.items.first(where: { $0.id == id }) else {
            shelfRenamingID = nil
            return
        }
        let source = item.url
        let result = ShelfRename.destination(for: source, newName: newName) { target in
            FileManager.default.fileExists(atPath: target.path)
                && !Self.isSameFile(target, source)
        }
        switch result {
        case .failure(let problem):
            showShelfNews(ShelfNotice(text: problem.message))
        case .success(let target):
            shelfRenamingID = nil
            guard target != item.url else { return }
            do {
                try Self.moveFile(from: item.url, to: target)
                relocateShelfFiles([ShelfMove(from: source, to: target)])
                showShelfNews(ShelfNotice(
                    text: "Renamed to “\(target.lastPathComponent)”.",
                    undo: .rename(ShelfRenameUndo(id: id, from: item.url, to: target))))
            } catch {
                showShelfNews(ShelfNotice(
                    text: "Couldn't rename \(item.name): \(error.localizedDescription)"))
            }
        }
    }

    private func undoShelfRename(_ undo: ShelfRenameUndo) {
        do {
            try Self.moveFile(from: undo.to, to: undo.from)
            relocateShelfFiles([ShelfMove(from: undo.to, to: undo.from)])
            showShelfNews(
                ShelfNotice(text: "Renamed back to “\(undo.from.lastPathComponent)”."))
        } catch {
            showShelfNews(ShelfNotice(
                text: "Couldn't undo the rename: \(error.localizedDescription)"))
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
