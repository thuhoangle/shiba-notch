import Foundation
import NotchCore
import UniformTypeIdentifiers

enum ShelfSendTarget: Hashable {
    case newChat
    case chat(UUID)
    case session(String)
}

/// What the Send to menu offers. Built once per menu, as it reads every file on disk.
struct ShelfSendOptions {
    let fileCount: Int
    /// False while Chat is turned off in Settings.
    let offersChats: Bool
    /// Newest first.
    let chats: [Chat]
    let sessions: [AgentSession]
    /// Why nothing can take the files; nil when something can.
    let blocker: String?

    var title: String {
        fileCount == 1 ? "Send 1 file to…" : "Send \(fileCount) files to…"
    }
}

extension AppModel {
    func shelfSendOptions(from item: ShelfItem? = nil) -> ShelfSendOptions {
        let files = shelfActionFiles(from: item)
        let facts = Self.shelfSendFacts(files.urls, staged: hasStagedShelf)
        let offersChats = features.isOn(.chat)
        let chats = offersChats
            ? chat.chats.filter(canTakeFiles).sorted { $0.updatedAt > $1.updatedAt } : []
        let sessions = sessions.filter(canTakeFiles)
        let targets = (offersChats ? [.newChat] : []) + chats.map { ShelfSendTarget.chat($0.id) }
            + sessions.map { .session($0.id) }
        let isTaken = targets.contains { !shelfSendPlan(facts, to: $0).going.isEmpty }
        let blocker = isTaken ? nil : offersChats ? AttachNotice.text(
            attached: 0, reasons: shelfSendPlan(facts, to: .newChat).refused.map(\.reason.message),
            note: files.missingNote) : "No running session can take files."
        return ShelfSendOptions(
            fileCount: files.urls.count, offersChats: offersChats, chats: chats,
            sessions: sessions, blocker: blocker)
    }

    /// Puts the files in the target's field and shows it; the user types and sends. When the
    /// target can take none of them the Shelf stays up and says why.
    func sendShelf(to target: ShelfSendTarget, from item: ShelfItem? = nil) {
        let files = shelfActionFiles(from: item)
        // The menu may have been open while the chat was deleted or the session ended.
        guard isAvailable(target) else {
            showShelfNews(
                ShelfNotice(text: "That chat or session can't take files any more."))
            return
        }
        let facts = Self.shelfSendFacts(files.urls, staged: hasStagedShelf)
        let plan = shelfSendPlan(facts, to: target)
        let refusals = plan.refused.map(\.reason.message)
        guard !plan.going.isEmpty else {
            showShelfNews(AttachNotice.text(
                attached: 0, reasons: refusals, note: files.missingNote
            ).map { ShelfNotice(text: $0) })
            return
        }
        onPinForTyping?()
        switch target {
        case .newChat:
            sendToChat(nil, plan.going, refusals: refusals, note: files.missingNote)
        case .chat(let id):
            sendToChat(id, plan.going, refusals: refusals, note: files.missingNote)
        case .session(let id):
            focusesNextField = true
            panelTab = .sessions
            selectedAgentID = id
            let rejections = attachToReply(plan.going, sessionId: id)
            replyNotices[id] = AttachNotice.text(
                attached: plan.going.count - rejections.count,
                reasons: refusals + rejections.map(\.localizedDescription),
                note: files.missingNote)
        }
    }

    /// Files usually copy in sooner than this, so the chat opens with them in place and nothing
    /// in it moves. A slow copy must not make the click look ignored.
    private static let chatOpeningWait: Duration = .milliseconds(200)

    private func sendToChat(_ id: UUID?, _ files: [URL], refusals: [String], note: String?) {
        let opening = Task {
            // Cancelling ends the wait early, so this opens the chat once either way.
            try? await Task.sleep(for: Self.chatOpeningWait)
            focusesNextField = true
            panelTab = .chat
            selectedChatID = id
        }
        Task {
            await importChatAttachments(files, for: id, refusals: refusals, note: note)
            opening.cancel()
        }
    }

    /// A reply names files by path, so one the app made for the shelf must outlive the shelf:
    /// while it waits in the field, then until the session that was sent it ends.
    var replyFilesInUse: [URL] {
        let waiting = replyAttachments.values.joined().compactMap { attachment -> URL? in
            if case .file(let url) = attachment.content { url } else { nil }
        }
        return waiting + outbox.filesInUse(now: Date(), lifetime: Self.attachmentLifetime)
    }

    /// A chat moved to Claude Desktop has no field here.
    private func canTakeFiles(_ chat: Chat) -> Bool { !chat.isInDesktop }

    /// The reply field is off for a session without a socket, a Code chat's own included.
    private func canTakeFiles(_ session: AgentSession) -> Bool {
        messagingSocket(for: session.id) != nil
    }

    private func isAvailable(_ target: ShelfSendTarget) -> Bool {
        switch target {
        case .newChat: features.isOn(.chat)
        case .chat(let id): features.isOn(.chat) && (chat.chat(id).map(canTakeFiles) ?? false)
        case .session(let id): sessions.first { $0.id == id }.map(canTakeFiles) ?? false
        }
    }

    private func shelfSendPlan(
        _ files: [ShelfSendFile], to target: ShelfSendTarget
    ) -> ShelfSendPlan {
        let room: ShelfSendPlan.Target = switch target {
        case .newChat: .chat(draftBytes: draftBytes(nil))
        case .chat(let id): .chat(draftBytes: draftBytes(id))
        case .session(let id): .reply(existingCount: replyAttachments[id]?.count ?? 0)
        }
        return ShelfSendPlan(files, to: room)
    }

    private func draftBytes(_ id: UUID?) -> Int {
        chatAttachments(for: id).reduce(0) { $0 + $1.byteCount }
    }

    private var hasStagedShelf: Bool {
        #if DEBUG
        !stagedShelfFacts.isEmpty
        #else
        false
        #endif
    }

    /// The shot run's made-up files are not on disk, so they are taken to be small.
    private static func shelfSendFacts(_ urls: [URL], staged: Bool) -> [ShelfSendFile] {
        guard staged else { return urls.compactMap(ShelfSendFile.init(reading:)) }
        return urls.map {
            ShelfSendFile(
                url: $0, type: UTType(filenameExtension: $0.pathExtension), byteCount: 1,
                isRegularFile: true)
        }
    }
}
