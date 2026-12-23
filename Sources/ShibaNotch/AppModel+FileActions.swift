import AppKit
import NotchCore

/// Files dragged onto the notch from outside, and where they can go.
struct FileDrop: Equatable {
    let files: [URL]
    let offersShelf: Bool
    let offersActions: Bool
    /// Convert or Resize was dropped on and waits for its choice; the drag is over by then.
    var choosing: FileAction?
}

/// The line under every tab while a file action works, and after it ends.
struct FileActionStatus: Equatable, Identifiable {
    let id = UUID()
    let text: String
    var isWorking = false
    /// Shown in Finder by the button on a finished line.
    var made: [URL] = []
}

extension AppModel {
    /// Called once a file drag reaches the closed notch. Shelf rows only move between shelves,
    /// so they get the Shelf tab and no drop page.
    func beginFileDrag(_ pasteboard: NSPasteboard) {
        if !ShelfItemWriter.itemIDs(in: pasteboard).isEmpty {
            if features.isOn(.shelf) { showShelfForDrop() }
            return
        }
        let files = pasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        selectedAgentID = nil
        fileDrop = FileDrop(
            files: files, offersShelf: features.isOn(.shelf),
            offersActions: features.isOn(.fileActions))
    }

    /// The button came up. A drop that is waiting for a choice keeps the page.
    func endFileDrag() {
        if fileDrop?.choosing == nil { fileDrop = nil }
    }

    /// AirDrop closes the notch for the system's sheet. The other actions keep the panel on their
    /// status, pinned, instead of falling back to whichever tab was open before the drag.
    func dropOnFileAction(_ action: FileAction) {
        guard let drop = fileDrop, action.accepts(drop.files) else { return }
        if action == .airDrop {
            fileDrop = nil
            onFocused?()
            airDropFiles(drop.files)
        } else if action.choices.isEmpty {
            fileDrop = nil
            showsFileActionPage = true
            onPinForTyping?()
            runFileAction(action, choice: nil, on: drop.files)
        } else {
            fileDrop?.choosing = action
            // The chooser is shorter than the drop page, so the pointer that dropped may now be
            // below the panel; pinned, it waits for a click instead of closing.
            onPinForTyping?()
        }
    }

    func chooseFileAction(_ choice: FileActionChoice) {
        guard let drop = fileDrop, let action = drop.choosing else { return }
        fileDrop = nil
        showsFileActionPage = true
        runFileAction(action, choice: choice, on: drop.files)
    }

    func cancelFileDrop() {
        fileDrop = nil
    }

    func cancelFileAction() {
        fileActionTask?.cancel()
    }

    func runFileAction(_ action: FileAction, choice: FileActionChoice?, on files: [URL]) {
        if action == .airDrop {
            airDropFiles(files)
            return
        }
        fileActionTask?.cancel()
        let working = FileActionStatus(
            text: FileActionReport.working(action, files), isWorking: true)
        fileActionStatus = working
        fileActionTask = Task { [weak self] in
            let outcome = await FileActionRunner.run(action, choice: choice, on: files)
            // A newer action replaced this one; its line and the clipboard are that one's.
            guard let self, fileActionStatus?.id == working.id else { return }
            if let text = outcome.text {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
            fileActionStatus = FileActionStatus(
                text: FileActionReport.finished(action, outcome), made: outcome.made)
        }
    }

    /// On its own page the line is all the panel shows, so dismissing it closes the notch.
    func dismissFileActionStatus() {
        fileActionStatus = nil
        if showsFileActionPage {
            showsFileActionPage = false
            onFocused?()
        }
    }

    func revealFileActionResults() {
        guard let made = fileActionStatus?.made, !made.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(made)
    }
}

/// The words on the status line.
enum FileActionReport {
    static func working(_ action: FileAction, _ files: [URL]) -> String {
        let verb = switch action {
        case .convert: "Converting"
        case .resize: "Resizing"
        case .compress: "Compressing"
        case .removeBackground: "Removing the background from"
        case .extractText: "Reading the text in"
        case .makePDF: "Making a PDF of"
        case .airDrop: "Sending"
        }
        return "\(verb) \(naming(files))…"
    }

    static func finished(_ action: FileAction, _ outcome: FileActionOutcome) -> String {
        var parts: [String] = []
        if !outcome.made.isEmpty {
            let made = naming(outcome.made)
            parts.append(action == .extractText
                ? "Copied the text and saved \(made)."
                : "Saved \(made) next to the original.")
        }
        for failure in outcome.failures {
            parts.append("Skipped \(failure.name): \(failure.reason).")
        }
        if outcome.wasCancelled { parts.append("Stopped before the rest.") }
        return parts.isEmpty ? "Nothing was made." : parts.joined(separator: " ")
    }

    private static func naming(_ files: [URL]) -> String {
        files.count == 1 ? files[0].lastPathComponent : "\(files.count) files"
    }
}

extension AppModel {
    /// Accessibility was allowed or taken back while Snap zones is on.
    func snapAccessChanged() {
        onSnapZonesChanged?(features.isOn(.snapZones))
    }
}

extension AppModel {
    /// The image actions a shelf menu offers for its files: none while File actions is off or
    /// any of the files is not an image. Reads every file on disk, so asked once per menu.
    func availableShelfFileActions(from item: ShelfItem? = nil) -> [FileAction] {
        guard features.isOn(.fileActions) else { return [] }
        let files = shelfActionFiles(from: item).urls
        return FileAction.allCases.filter { $0 != .airDrop && $0.accepts(files) }
    }

    func runShelfFileAction(
        _ action: FileAction, choice: FileActionChoice?, from item: ShelfItem? = nil
    ) {
        let files = shelfActionFiles(from: item)
        guard !files.urls.isEmpty else {
            showShelfNews(files.missingNote.map { ShelfNotice(text: $0) })
            return
        }
        runFileAction(action, choice: choice, on: files.urls)
    }
}
