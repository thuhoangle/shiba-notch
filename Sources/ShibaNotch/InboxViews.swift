import NotchCore
import SwiftUI

/// Pinned under the Inbox list, so it stays in reach however far the list scrolls.
struct InboxFooter: View {
    let model: AppModel

    var body: some View {
        HStack {
            Spacer()
            Button("Clear all", action: model.clearInbox)
                .buttonStyle(PanelTextButtonStyle())
                .panelHint("Dismiss finished turns, failing CI and files. Approvals "
                    + "and questions stay.")
        }
        .padding(.horizontal, 8)
        .padding(.top, 4)
        .overlay(alignment: .top) { Theme.separator.frame(height: 1) }
    }
}

/// Everything waiting on the user, newest first: approvals, questions, finished turns and the
/// user's own red CI. It replaces the old pinned approvals block, so no tab is ever locked.
struct InboxSection: View {
    let model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let rowTransition = AnyTransition.asymmetric(
        insertion: .opacity
            .combined(with: .offset(y: -8))
            .combined(with: .scale(scale: 0.96, anchor: .top)),
        removal: .opacity.combined(with: .offset(y: -4)).animation(.strongEaseOut(0.14))
    )

    var body: some View {
        let items = model.inboxItems
        VStack(alignment: .leading, spacing: 8) {
            if items.isEmpty {
                CarouselEmptyState(
                    title: "Nothing needs you",
                    subtitle: "Approvals, questions, finished turns and failing CI land here."
                )
                .onAppear { model.agentHooks.refresh() }
                if model.agentHooks.status == .notConnected {
                    ConnectAgentsLink { model.openSettings(tab: .agents) }
                }
            }
            ForEach(items) { item in
                row(item, firstPermissionID: Self.firstPermissionID(items))
                    .transition(reduceMotion ? .opacity : Self.rowTransition)
            }
        }
        .animation(.strongEaseOut(0.2), value: items.map(\.id))
        .onChange(of: items, initial: true) { model.markFailingCISeen() }
    }

    @ViewBuilder private func row(_ item: InboxItem, firstPermissionID: UUID?) -> some View {
        let decide = { (id: UUID, decision: ApprovalDecision) in
            model.decide(id: id, decision: decision)
        }
        switch item {
        case let .approval(approval):
            if let question = approval.question {
                QuestionRow(approval: approval, question: question, decide: decide)
            } else {
                ApprovalRow(
                    approval: approval, isFirst: approval.id == firstPermissionID, decide: decide)
            }
        case let .completion(completion):
            InboxCompletionCard(
                completion: completion,
                onOpen: { model.openCompletion(completion) },
                onDismiss: { model.dismissInboxCompletion(sessionId: completion.sessionId) }
            )
        case let .failingCI(pr):
            InboxCICard(
                pr: pr,
                onOpen: { model.openPullRequest(pr) },
                onDismiss: { model.dismissFailingCI(pr) }
            )
        case let .agentFiles(card):
            AgentFilesCardView(
                card: card,
                onAttach: model.canAttach(card) ? {
                    if let id = card.sessionId {
                        model.attachToReply(card.files.map(\.file), sessionId: id)
                    }
                } : nil,
                onClose: { model.closeFilesCard(id: card.id) }
            )
        }
    }

    /// Command-Return and Command-Delete go to the topmost permission card, the oldest, so a
    /// new approval never takes the shortcut over; questions take none.
    private static func firstPermissionID(_ items: [InboxItem]) -> UUID? {
        for item in items {
            if case let .approval(approval) = item, approval.question == nil { return approval.id }
        }
        return nil
    }
}

private struct InboxCompletionCard: View {
    let completion: Completion
    let onOpen: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        InboxCard(
            tile: FinishedAvatar(),
            title: "Finished",
            subject: completion.project,
            detail: completion.summary,
            date: completion.finishedAt
        ) {
            DismissButton(action: onDismiss)
                .accessibilityLabel("Dismiss \(completion.project)")
            if completion.canOpen {
                Button("Open", action: onOpen)
                    .buttonStyle(ActionButtonStyle(fill: Theme.surfaceControl))
                    .accessibilityLabel("Open \(completion.project)")
            }
        }
    }
}

private struct InboxCICard: View {
    let pr: PullRequest
    let onOpen: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        InboxCard(
            tile: CIFailingAvatar(),
            title: "CI failing",
            subject: "\(pr.repo)#\(pr.number)",
            detail: pr.title,
            date: pr.updatedAt
        ) {
            DismissButton(action: onDismiss)
                .accessibilityLabel("Dismiss pull request \(pr.number) until the next push")
            Button("Open", action: onOpen)
                .buttonStyle(ActionButtonStyle(fill: Theme.surfaceControl))
                .accessibilityLabel("Open pull request \(pr.number)")
        }
    }
}

/// Tile, title line with the subject and age, one detail line, then the card's actions.
private struct InboxCard<Tile: View, Actions: View>: View {
    let tile: Tile
    let title: String
    let subject: String
    let detail: String?
    let date: Date?
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            tile
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title).font(.system(size: 12, weight: .semibold)).fixedSize()
                    Text(verbatim: subject)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let date { AgeText(since: date) }
                }
                if let detail {
                    Text(verbatim: detail)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(2)
                        .panelHint(detail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 4) { actions }
        }
        .padding(8)
        .background(CardBackground())
        .accessibilityElement(children: .contain)
    }
}

/// The card's status glyph: color and symbol together, so state never rides on color alone.
struct InboxTile: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(color)
            .frame(width: 24, height: 24)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.surfaceControl)
            )
            .accessibilityHidden(true)
    }
}

struct DismissButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.textTertiary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .help("Dismiss")
    }
}

/// "now", "4m", "3h" on a 30 s tick, which is all minute resolution needs.
struct AgeText: View {
    let since: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            Text(ShortAge.format(since: since, now: context.date))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Theme.textTertiary)
                .fixedSize()
        }
        .panelHint(since.formatted(date: .abbreviated, time: .shortened))
        .accessibilityHint(since.formatted(date: .abbreviated, time: .shortened))
    }
}

/// First run: no agent sends events yet, so point at the screen that wires them up.
private struct ConnectAgentsLink: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Connect Claude Code in Settings", systemImage: "arrow.up.right")
                .labelStyle(.titleAndIcon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.statusWorkingText)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
    }
}
