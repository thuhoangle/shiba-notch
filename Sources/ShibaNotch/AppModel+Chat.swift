import AppKit
import NotchCore
import UniformTypeIdentifiers

extension AppModel {
    static func chatConfiguration() -> ChatRunner.Configuration {
        ChatRunner.Configuration(
            store: ChatStore(directory: ChatStore.defaultDirectory),
            workspace: ChatStore.defaultWorkspace,
            resolveExecutable: { await ChatExecutableLocator.locate($0.executableName) },
            codexDefaultModel: { ChatModelCatalog.codexDefaultModel() })
    }

    var chatModelOptions: [ChatModelOption] {
        switch chatAgent {
        case .claude: ChatModelCatalog.claude
        case .codex: codexModels
        }
    }

    func chatModelLabel(_ id: String?, agent: ChatAgent) -> String {
        guard let id else { return "Default" }
        let options = agent == .claude ? ChatModelCatalog.claude : codexModels
        return options.first { $0.id == id }?.label ?? id
    }

    func chatActivity(_ id: UUID) -> ChatActivity? {
        #if DEBUG
            if let staged = stagedChatActivities[id] { return staged }
        #endif
        return chat.activities[id]
    }

    func selectChatAgent(_ agent: ChatAgent) {
        guard agent != chatAgent else { return }
        chatAgent = agent
        chatModel = nil
        if !chatMode.isAvailable(for: agent) { chatMode = .ask }
    }

    /// Why Code can't be picked for the next chat, or nil when it can.
    var codeModeBlocker: String? {
        if chatAgent != .claude {
            return "Codex can't ask before it edits, so Code is Claude only."
        }
        if !agentHooks.asksTheNotchForPermission {
            return "Code asks you in the notch before each edit or command. Connect Claude "
                + "Code's hooks in Settings → Agents first."
        }
        return nil
    }

    func selectChatMode(_ mode: ChatMode) {
        guard mode != .code || codeModeBlocker == nil else { return }
        chatMode = mode
        if mode.needsProject, chatProject == nil { chatProject = chatProjects.first?.url }
    }

    /// Reading every transcript folder took 0.6–0.9 s for about 550 folders, so the Chat tab
    /// rescans at most this often.
    static let chatProjectsRescanInterval: TimeInterval = 5 * 60

    /// Reads the project candidates off the main actor; the Chat tab calls this when it opens.
    func refreshChatProjects(now: Date = .now) async {
        agentHooks.refresh()
        if let scanned = chatProjectsScannedAt,
            now.timeIntervalSince(scanned) < Self.chatProjectsRescanInterval
        {
            return
        }
        chatProjectsScannedAt = now
        let picked = chat.chats.compactMap { chat in chat.projectPath.map { ($0, chat.updatedAt) } }
        let live = sessions.map { ($0.cwd, $0.lastEventAt) }
        let excluded = ChatProjects.temporaryFolders
        let projectsFolder = Self.claudeProjectsFolder
        let found = await Task.detached(priority: .utility) {
            let transcripts = ChatProjects.transcriptFolders(in: projectsFolder)
            return ChatProjects.list(
                candidates: picked + live + transcripts, excluding: excluded)
        }.value
        chatProjects = found
        if chatMode.needsProject, chatProject == nil { chatProject = found.first?.url }
    }

    static var claudeProjectsFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
    }

    /// Locks the chats Claude Desktop took over without the notch's own handoff: ones moved
    /// before the notch recorded moves, or resumed from Desktop. Skips a chat that is
    /// answering, whose run is the notch's own.
    func lockChatsOpenedInDesktop(now: Date = .now) async {
        let unlocked = chat.chats.filter {
            $0.agent == .claude && $0.sessionStarted && !$0.isInDesktop
                && !chat.isAnswering($0.id)
        }
        let sessions = Set(unlocked.compactMap(\.sessionID))
        guard !sessions.isEmpty else { return }
        let folder = Self.claudeProjectsFolder
        let found = await Task.detached(priority: .utility) {
            DesktopHandoffScan.sessionsInDesktop(sessions, projectsFolder: folder)
        }.value
        for moved in unlocked where moved.sessionID.map(found.contains) == true {
            guard !chat.isAnswering(moved.id), chat.chat(moved.id)?.isInDesktop == false
            else { continue }
            chat.setMovedToDesktop(moved.id, at: now)
        }
    }

    func pickChatProject() {
        onPinForTyping?()
        rememberFrontApp()
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose the folder this chat can read"
        panel.prompt = "Choose"
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        panel.begin { [weak self] response in
            let url = response == .OK ? panel.url : nil
            Task { @MainActor in
                self?.onPickerClosed?()
                if let url { self?.chatProject = url }
            }
        }
    }

    func startChat() {
        if let problem = chat.attachmentStore.problem(with: newChatAttachments, agent: chatAgent) {
            chatNotice = problem.message
            return
        }
        if chatMode.needsProject, chatProject == nil {
            chatNotice = "Pick a project folder for \(chatMode.displayName) first."
            return
        }
        if chatMode == .code, let blocker = codeModeBlocker {
            chatNotice = blocker
            return
        }
        guard
            let id = chat.startChat(
                agent: chatAgent, model: chatModel, mode: chatMode, project: chatProject,
                text: newChatDraft, attachments: newChatAttachments)
        else { return }
        newChatDraft = ""
        newChatAttachments = []
        chatNotice = nil
        selectedChatID = id
    }

    func sendChat(_ id: UUID) {
        let draft = ChatDraft(text: chatDrafts[id] ?? "", attachments: chatAttachments(for: id))
        guard !draft.isEmpty, let agent = chat.chat(id)?.agent else { return }
        // A message typed while an answer streams joins the queued one, so the limit counts both.
        let queued = chat.activities[id]?.queued?.attachments ?? []
        if let problem = chat.attachmentStore.problem(
            with: queued + draft.attachments, agent: agent)
        {
            chatNotice = problem.message
            return
        }
        chatNotice = nil
        chat.send(draft.text, attachments: draft.attachments, to: id)
        chatDrafts[id] = nil
        chatDraftAttachments[id] = nil
    }

    /// Puts a queued message that was not sent back in the field, ahead of anything typed since.
    func restoreReturnedChatDraft(_ id: UUID) {
        guard let returned = chat.takeReturnedDraft(id) else { return }
        let merged = returned.appending(
            ChatDraft(text: chatDrafts[id] ?? "", attachments: chatAttachments(for: id)))
        chatDrafts[id] = merged.text.isEmpty ? nil : merged.text
        chatDraftAttachments[id] = merged.attachments.isEmpty ? nil : merged.attachments
    }

    /// The files waiting in a field: a thread's composer, or the new-chat card for `nil`.
    func chatAttachments(for id: UUID?) -> [ChatAttachment] {
        guard let id else { return newChatAttachments }
        return chatDraftAttachments[id] ?? []
    }

    private func setChatAttachments(_ attachments: [ChatAttachment], for id: UUID?) {
        if let id {
            chatDraftAttachments[id] = attachments.isEmpty ? nil : attachments
        } else {
            newChatAttachments = attachments
        }
    }

    func removeChatAttachment(_ attachment: ChatAttachment, from id: UUID?) {
        setChatAttachments(chatAttachments(for: id).filter { $0.id != attachment.id }, for: id)
        chat.attachmentStore.discard([attachment])
    }

    /// Quick Look over the files of one message or draft, starting at `attachment`; the arrow
    /// keys move between them. The notch stays pinned while the preview is up, and hands
    /// activation back once it collapses.
    func previewChatAttachment(_ attachment: ChatAttachment, among attachments: [ChatAttachment]) {
        let store = chat.attachmentStore
        let present = attachments.filter {
            FileManager.default.fileExists(atPath: store.url(for: $0).path)
        }
        guard let index = present.firstIndex(of: attachment) else {
            chatNotice = "\(attachment.name) is no longer on this Mac."
            return
        }
        onPinForTyping?()
        rememberFrontApp()
        QuickLookPreview.shared.show(present.map(store.url(for:)), at: index)
    }

    func rememberFrontApp() {
        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            appBeforeActivation = front
        }
    }

    /// The panel stays open while the picker is up: pinning ignores the pointer leaving, and
    /// the picker sits above the notch's window level. The app is an accessory app, so it
    /// activates first or the picker opens behind the frontmost app.
    func pickChatAttachments(for id: UUID?) {
        onPinForTyping?()
        rememberFrontApp()
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Attach images, PDFs or text files"
        panel.prompt = "Attach"
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        panel.begin { [weak self] response in
            let urls = response == .OK ? panel.urls : []
            Task { @MainActor in
                self?.onPickerClosed?()
                await self?.importChatAttachments(urls, for: id)
            }
        }
    }

    /// Command-V with files or a copied image on the pasteboard attaches them to the draft of
    /// `id`; text is left to the field. Returns whether the paste was taken.
    func pasteChatAttachments(for id: UUID?) -> Bool {
        let pasteboard = NSPasteboard.general
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options)
            as? [URL] ?? []
        let image = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff)
        let action = AttachmentIntake.pasteAction(
            hasFileURLs: !urls.isEmpty, hasImage: image != nil,
            hasText: pasteboard.string(forType: .string) != nil)
        guard action == .attach else { return false }
        beginChatImport(id)
        Task {
            defer { endChatImport(id) }
            if urls.isEmpty, let image {
                await importChatImages([image], named: "Pasted image", for: id)
            } else {
                await importChatAttachments(urls, for: id)
            }
        }
        return true
    }

    /// Files and pictures dropped on the chat field join the draft of `id`, as a paste does.
    func dropChatAttachments(_ providers: [NSItemProvider], for id: UUID?) async {
        beginChatImport(id)
        defer { endChatImport(id) }
        var files: [URL] = []
        var images: [Data] = []
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                if let url = await Self.fileURL(from: provider) { files.append(url) }
            } else if let data = await Self.imageData(from: provider) {
                images.append(data)
            }
        }
        await importChatAttachments(files, for: id)
        await importChatImages(images, named: "Dropped image", for: id)
    }

    func isImportingChatAttachments(for id: UUID?) -> Bool {
        chatImports[id, default: 0] > 0
    }

    /// Counted, not flagged: a paste and a drop can import into one draft at once, and Send
    /// must wait for the last of them.
    private func beginChatImport(_ id: UUID?) {
        chatImports[id, default: 0] += 1
    }

    private func endChatImport(_ id: UUID?) {
        let remaining = chatImports[id, default: 1] - 1
        chatImports[id] = remaining > 0 ? remaining : nil
    }

    /// The store imports files, so picture bytes go through temporary ones; it reads the kind
    /// from the bytes, not the name.
    private func importChatImages(_ images: [Data], named name: String, for id: UUID?) async {
        guard !images.isEmpty else { return }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShibaNotch-images-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        var files: [URL] = []
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (index, data) in images.enumerated() {
                let file = folder.appendingPathComponent(index == 0 ? name : "\(name) \(index + 1)")
                try data.write(to: file)
                files.append(file)
            }
        } catch {
            chatNotice = "Could not read the image: \(error.localizedDescription)"
            return
        }
        await importChatAttachments(files, for: id)
    }

    private static func fileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                continuation.resume(returning: url)
            }
        }
    }

    private static func imageData(from provider: NSItemProvider) async -> Data? {
        guard provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else {
            return nil
        }
        return await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) {
                data, _ in continuation.resume(returning: data)
            }
        }
    }

    /// Copies the files in off the main actor (an image may be converted to PNG), keeping the
    /// message under the per-message total; each file that can't be attached gets a line.
    func importChatAttachments(_ urls: [URL], for id: UUID?) async {
        guard !urls.isEmpty else { return }
        beginChatImport(id)
        defer { endChatImport(id) }
        let store = chat.attachmentStore
        let results = await Task.detached(priority: .userInitiated) {
            urls.map { url in Result { try store.importFile(url) } }
        }.value
        // The chat may have been deleted while the picker was up.
        if let id, chat.chat(id) == nil {
            store.discard(results.compactMap { try? $0.get() })
            return
        }
        var attachments = chatAttachments(for: id)
        var problems: [String] = []
        for result in results {
            switch result {
            case .success(let attachment):
                let total = attachments.reduce(0) { $0 + $1.byteCount } + attachment.byteCount
                if total > ChatAttachmentStore.messageLimit {
                    store.discard([attachment])
                    problems.append("\(attachment.name) would take this message over 20 MB.")
                } else {
                    attachments.append(attachment)
                }
            case .failure(let error):
                problems.append(
                    (error as? ChatAttachmentError)?.message ?? error.localizedDescription)
            }
        }
        setChatAttachments(attachments, for: id)
        if !problems.isEmpty { chatNotice = problems.joined(separator: " ") }
        chatFieldFocusRequest += 1
    }

    /// In `-p` a timed-out approval is a denial, so a Code chat gets longer than the default
    /// window to answer; still under notch-hook.sh's 120 s wait.
    static let codeChatApprovalWindow: Duration = .seconds(110)

    func approvalWindow(forSession sessionID: String) -> Duration? {
        chat.codeChat(owning: sessionID) == nil ? nil : Self.codeChatApprovalWindow
    }

    /// The approval a Code chat is waiting on, if the notch has it.
    func pendingApproval(forChat id: UUID) -> PendingApproval? {
        guard let session = chat.chat(id)?.sessionID, chat.codeChat(owning: session)?.id == id
        else { return nil }
        return approvals.first { $0.sessionId == session && $0.question == nil }
    }

    /// Shows a chat's thread in an open, pinned panel.
    func openChat(_ id: UUID) {
        panelTab = .chat
        selectedChatID = id
        onPinForTyping?()
    }

    /// Stopping kills the CLI; an approval it waited on would otherwise sit in the notch
    /// until its deadline.
    func stopChat(_ id: UUID) {
        chat.stop(id)
        dropApprovals(ofChat: id)
    }

    private func dropApprovals(ofChat id: UUID) {
        guard let session = chat.chat(id)?.sessionID, chat.codeChat(owning: session)?.id == id
        else { return }
        for approval in approvals where approval.sessionId == session {
            decide(id: approval.id, decision: .passthrough)
        }
    }

    func deleteChat(_ id: UUID) {
        dropApprovals(ofChat: id)
        chat.delete(id)
        chat.attachmentStore.discard(chatAttachments(for: id))
        chatDraftAttachments[id] = nil
        chatDrafts[id] = nil
        try? FileManager.default.removeItem(at: Self.terminalScriptURL(for: id))
        if selectedChatID == id { selectedChatID = nil }
    }

    /// Opens the default app for `.command` files (Terminal unless the user changed it) on a
    /// script that resumes this chat in the interactive CLI. A script file avoids the
    /// Automation permission that scripting a terminal would need.
    func continueChatInTerminal(_ id: UUID) {
        guard let chat = chat.chat(id) else { return }
        let directory: URL
        do {
            directory = try self.chat.directory(for: chat)
        } catch {
            chatNotice = (error as? ChatFailure)?.message ?? error.localizedDescription
            return
        }
        guard let command = ChatCommand.terminalCommand(for: chat, directory: directory) else {
            chatNotice = "This chat has no CLI session yet. Send a message first."
            return
        }
        let url = Self.terminalScriptURL(for: id)
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "#!/bin/zsh -l\n\(command)\n".write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: url.path)
        } catch {
            chatNotice = "Couldn't write the Terminal script: \(error.localizedDescription)"
            return
        }
        chatNotice =
            NSWorkspace.shared.open(url) ? nil : "macOS couldn't open \(url.lastPathComponent)."
    }

    /// Hands this chat's Claude session to Claude Desktop, which lists it from then on. The
    /// notch keeps the chat as it was and stops sending: a message sent from both places would
    /// write one session twice. The chat counts as moved from the click on, so nothing is sent
    /// while `claude --desktop` runs; a handoff that fails takes the move back.
    func openChatInDesktop(_ id: UUID) async {
        guard let chat = chat.chat(id), !self.chat.isAnswering(id) else { return }
        var handedOff = chat.isInDesktop
        if !handedOff { self.chat.setMovedToDesktop(id, at: .now) }
        defer { if !handedOff { self.chat.setMovedToDesktop(id, at: nil) } }
        let directory: URL
        do {
            directory = try self.chat.directory(for: chat)
        } catch {
            chatNotice = (error as? ChatFailure)?.message ?? error.localizedDescription
            return
        }
        guard let claude = await ChatExecutableLocator.locate(ChatAgent.claude.executableName)
        else {
            chatNotice = "Couldn't find the claude CLI."
            return
        }
        guard
            let launch = ChatCommand.desktopHandoff(
                for: chat, directory: directory, claude: claude),
            let executable = launch.first
        else {
            chatNotice = "This chat has no Claude session yet. Send a message first."
            return
        }
        do {
            _ = try await ProcessRunner(timeout: .seconds(30))
                .run(executable, Array(launch.dropFirst()))
            handedOff = true
            chatNotice = nil
        } catch ProcessRunnerError.nonZeroExit(_, _, let stderr, let stdout) {
            let output = stdout.isEmpty ? Data(stderr.utf8) : stdout
            chatNotice = ChatCommand.desktopHandoffMessage(output)
        } catch {
            chatNotice = "Couldn't open Claude Desktop: \(error.localizedDescription)"
        }
    }

    /// Kept out of the chat folder, which stays empty for the CLIs.
    private static func terminalScriptURL(for id: UUID) -> URL {
        ChatStore.defaultDirectory.deletingLastPathComponent()
            .appendingPathComponent("terminal", isDirectory: true)
            .appendingPathComponent("continue-\(id.uuidString).command")
    }
}
