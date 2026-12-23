import Foundation

/// One thing in the Inbox tab, keyed so SwiftUI keeps rows stable across refreshes.
public enum InboxItem: Identifiable, Equatable, Sendable {
    case approval(PendingApproval)
    case completion(Completion)
    case failingCI(PullRequest)
    case agentFiles(AgentFilesCard)

    public var id: String {
        switch self {
        case let .approval(approval): "approval-\(approval.id.uuidString)"
        case let .completion(completion): "completion-\(completion.sessionId)"
        case let .failingCI(pr): "ci-\(pr.id)"
        case let .agentFiles(card): "files-\(card.id.uuidString)"
        }
    }

    /// Unknown PR update times sort last rather than first.
    public var date: Date {
        switch self {
        case let .approval(approval): approval.createdAt
        case let .completion(completion): completion.finishedAt
        case let .failingCI(pr): pr.updatedAt ?? .distantPast
        case let .agentFiles(card): card.receivedAt
        }
    }

    /// Only these block an agent, so only these earn the orange tab badge.
    public var isBlocking: Bool {
        if case .approval = self { return true }
        return false
    }
}

public enum InboxFeed {
    /// Approvals first, by arrival like the banner, so a new one lands below the card being
    /// read instead of sliding its Allow under the pointer. The rest follow newest first; the
    /// id tiebreak keeps equal dates from swapping between refreshes.
    /// CI counts only for the user's own ready PRs: a reviewer cannot fix someone else's red CI.
    public static func items(
        approvals: [PendingApproval],
        completions: [Completion],
        prs: [PullRequest],
        files: [AgentFilesCard] = [],
        ciDismissals: CIDismissals = CIDismissals()
    ) -> [InboxItem] {
        let waiting = approvals
            .sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
            .map(InboxItem.approval)
        let failing = failingCI(in: prs, hiddenBy: ciDismissals)
        let rest = completions.map(InboxItem.completion)
            + failing.map(InboxItem.failingCI)
            + files.map(InboxItem.agentFiles)
        return waiting + rest.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
    }

    /// Clear all skips approvals and questions: an agent waits on those. One card has its own
    /// close button, so the header shows from two.
    public static func showsClearAll(_ items: [InboxItem]) -> Bool {
        items.count { !$0.isBlocking } >= 2
    }

    /// The failing-CI cards that no set in `hidden` covers.
    public static func failingCI(
        in prs: [PullRequest], hiddenBy hidden: CIDismissals...
    ) -> [PullRequest] {
        prs.filter { pr in
            CIDismissals.isFailingCard(pr) && !hidden.contains { $0.hides(pr) }
        }
    }
}

/// Failing-CI cards the user closed, or saw in the Inbox and so cleared from the notch, by PR id,
/// each with the head SHA it failed on. A card stays hidden for that commit only, so the next push
/// that fails brings it back.
public struct CIDismissals: Equatable, Sendable {
    public private(set) var shaByPR: [String: String]

    public init(shaByPR: [String: String] = [:]) {
        self.shaByPR = shaByPR
    }

    static func isFailingCard(_ pr: PullRequest) -> Bool {
        pr.role == .authored && !pr.isDraft && pr.ciState == .failing
    }

    public mutating func dismiss(_ pr: PullRequest) {
        shaByPR[pr.id] = pr.headSha ?? ""
    }

    public func hides(_ pr: PullRequest) -> Bool {
        guard let dismissedSha = shaByPR[pr.id] else { return false }
        // A refresh whose enrichment failed has no SHA; keep the card hidden, not flickering.
        guard let headSha = pr.headSha else { return true }
        return headSha == dismissedSha
    }

    /// Drops entries for PRs that closed or moved on to a new commit. A CI re-run on the same
    /// commit keeps its entry. Call with the full PR list after a successful refresh.
    public mutating func prune(keeping prs: [PullRequest]) {
        let live = Set(prs.filter { hides($0) }.map(\.id))
        shaByPR = shaByPR.filter { live.contains($0.key) }
    }
}

/// Finished turns kept for the Inbox. Unlike `CompletionQueue` (the 6 s banner), these stay
/// until the session's next prompt, an Open, or a dismiss, so a turn that ended while the
/// panel was open or an approval waited is still listed.
public struct InboxCompletions: Equatable, Sendable {
    public static let capacity = 10

    /// Oldest first, one per session.
    public private(set) var entries: [Completion] = []

    public init() {}

    public mutating func add(_ completion: Completion) {
        remove(sessionId: completion.sessionId)
        entries.append(completion)
        if entries.count > Self.capacity { entries.removeFirst(entries.count - Self.capacity) }
    }

    public mutating func remove(sessionId: String) {
        entries.removeAll { $0.sessionId == sessionId }
    }
}

/// Files an agent sent with `shiba send`, or a proof that matched no session.
public struct AgentFilesCard: Identifiable, Equatable, Sendable {
    public let id: UUID
    /// nil when the sender ran outside every agent session; Attach to reply needs one.
    public let sessionId: String?
    public let project: String
    public let title: String?
    public let files: [StoredAgentFile]
    public let receivedAt: Date

    public init(
        id: UUID = UUID(), sessionId: String?, project: String, title: String?,
        files: [StoredAgentFile], receivedAt: Date
    ) {
        self.id = id
        self.sessionId = sessionId
        self.project = project
        self.title = title
        self.files = files
        self.receivedAt = receivedAt
    }

    /// "Photos" when every file is an image, else "Files".
    public var heading: String {
        files.allSatisfy(\.kind.isImage) ? "Photos" : "Files"
    }
}

/// Files cards stay until closed. Past `capacity` the oldest goes, and the caller deletes its
/// copies.
public struct AgentFilesCards: Equatable, Sendable {
    public static let capacity = 20

    /// Oldest first.
    public private(set) var entries: [AgentFilesCard] = []

    public init() {}

    /// Returns the card dropped to make room.
    public mutating func add(_ card: AgentFilesCard) -> AgentFilesCard? {
        entries.append(card)
        return entries.count > Self.capacity ? entries.removeFirst() : nil
    }

    /// Returns the card that was closed.
    public mutating func remove(id: UUID) -> AgentFilesCard? {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
        return entries.remove(at: index)
    }
}
