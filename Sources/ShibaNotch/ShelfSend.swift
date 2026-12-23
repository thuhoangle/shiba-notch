import NotchCore
import SwiftUI

/// The footer's Send to button: puts the selection, or the whole shelf, in a chat or a reply.
struct ShelfSendMenu: View {
    let model: AppModel

    var body: some View {
        let options = model.shelfSendOptions()
        Menu {
            ShelfSendItems(model: model, options: options)
        } label: {
            ShelfFooterIcon(symbol: "paperplane")
        }
        .menuStyle(.button)
        .buttonStyle(PressScaleStyle())
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(options.blocker != nil)
        .panelHint(options.blocker ?? options.title)
        .accessibilityLabel(options.title)
        .accessibilityHint(options.blocker ?? "")
    }
}

/// The same entries in a row's context menu, for that row or the selection it is in.
struct ShelfSendSubmenu: View {
    let model: AppModel
    let item: ShelfItem

    var body: some View {
        let options = model.shelfSendOptions(from: item)
        Menu("Send to", systemImage: "paperplane") {
            ShelfSendItems(model: model, options: options, item: item)
        }
        .disabled(options.blocker != nil)
        .accessibilityLabel(options.title)
    }
}

private struct ShelfSendItems: View {
    let model: AppModel
    let options: ShelfSendOptions
    var item: ShelfItem?

    private static let chatsShown = 5

    var body: some View {
        if options.offersChats {
            Button("New Chat", systemImage: "square.and.pencil") {
                model.sendShelf(to: .newChat, from: item)
            }
        }
        if !options.chats.isEmpty {
            Section("Chats") {
                chats(options.chats.prefix(Self.chatsShown))
                if options.chats.count > Self.chatsShown {
                    Menu("More…") { chats(options.chats.dropFirst(Self.chatsShown)) }
                }
            }
        }
        if !options.sessions.isEmpty {
            Section("Reply to a session") {
                ForEach(options.sessions) { session in
                    Button(Self.label(session)) {
                        model.sendShelf(to: .session(session.id), from: item)
                    }
                }
            }
        }
    }

    private func chats(_ chats: ArraySlice<Chat>) -> some View {
        ForEach(chats) { chat in
            Button(chat.title) { model.sendShelf(to: .chat(chat.id), from: item) }
        }
    }

    /// "shiba-notch · Fix the hover"; the project alone until the session has a title.
    private static func label(_ session: AgentSession) -> String {
        guard let title = session.title?.text else { return session.projectName }
        return "\(session.projectName) · \(title)"
    }
}
