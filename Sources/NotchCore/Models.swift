import Foundation

public enum AgentPhase: String, Codable, Sendable, Equatable {
    case working
    case waitingForApproval
    case needsInput
    case idle
    case ended
}

public struct AgentSession: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public var cwd: String
    public var phase: AgentPhase
    public var lastEventAt: Date
    public var lastMessage: String?
    /// The latest PreToolUse label, such as "Editing Navigation.swift"; cleared on Stop.
    public var activity: String?
    public var activityAt: Date?
    /// Set by UserPromptSubmit and cleared by Stop, so a turn's length is known when it ends.
    public var turnStartedAt: Date?
    public var focus: FocusTarget
    /// Set when the last turn ended on a rate limit; cleared by the next prompt.
    public var limitReached: LimitReached?

    public var projectName: String {
        URL(fileURLWithPath: cwd).lastPathComponent
    }

    public init(
        id: String,
        cwd: String,
        phase: AgentPhase,
        lastEventAt: Date,
        lastMessage: String? = nil,
        activity: String? = nil,
        activityAt: Date? = nil,
        turnStartedAt: Date? = nil,
        focus: FocusTarget = FocusTarget(),
        limitReached: LimitReached? = nil
    ) {
        self.id = id
        self.cwd = cwd
        self.phase = phase
        self.lastEventAt = lastEventAt
        self.lastMessage = lastMessage
        self.activity = activity
        self.activityAt = activityAt
        self.turnStartedAt = turnStartedAt
        self.focus = focus
        self.limitReached = limitReached
    }
}

/// Where a session runs, read by the hook script from the hook process's environment.
public struct FocusTarget: Codable, Sendable, Equatable {
    public var hostSessionId: String?
    public var entrypoint: String?
    public var termProgram: String?
    public var tmuxPane: String?

    enum CodingKeys: String, CodingKey {
        case hostSessionId = "host_session_id"
        case entrypoint
        case termProgram = "term_program"
        case tmuxPane = "tmux_pane"
    }

    public init(
        hostSessionId: String? = nil,
        entrypoint: String? = nil,
        termProgram: String? = nil,
        tmuxPane: String? = nil
    ) {
        self.hostSessionId = hostSessionId
        self.entrypoint = entrypoint
        self.termProgram = termProgram
        self.tmuxPane = tmuxPane
    }

    /// Fields that `newer` leaves empty keep their old value, so an event from a hook that
    /// lacks an env var does not erase what an earlier event reported.
    public func merged(with newer: FocusTarget) -> FocusTarget {
        FocusTarget(
            hostSessionId: Self.nonEmpty(newer.hostSessionId) ?? hostSessionId,
            entrypoint: Self.nonEmpty(newer.entrypoint) ?? entrypoint,
            termProgram: Self.nonEmpty(newer.termProgram) ?? termProgram,
            tmuxPane: Self.nonEmpty(newer.tmuxPane) ?? tmuxPane
        )
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}

public enum ApprovalDecision: String, Codable, Sendable, Equatable {
    case allow
    case deny
    /// No answer from the notch: Claude Code falls back to its own terminal prompt.
    case passthrough
}

public struct PendingApproval: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let sessionId: String
    public let cwd: String
    public let toolName: String
    public let summary: String
    public let createdAt: Date
    public let deadline: Date

    public init(
        id: UUID,
        sessionId: String,
        cwd: String,
        toolName: String,
        summary: String,
        createdAt: Date,
        deadline: Date
    ) {
        self.id = id
        self.sessionId = sessionId
        self.cwd = cwd
        self.toolName = toolName
        self.summary = summary
        self.createdAt = createdAt
        self.deadline = deadline
    }
}

public enum CIState: String, Codable, Sendable, Equatable {
    case none
    case pending
    case passing
    case failing
}

public enum PRRole: String, Codable, Sendable, Equatable {
    case authored
    case reviewRequested
    case watchedRepo
}

public struct PullRequest: Identifiable, Codable, Sendable, Equatable {
    public var id: String { "\(repo)#\(number)" }
    public let repo: String
    public let number: Int
    public let title: String
    public let url: URL
    public let isDraft: Bool
    public let role: PRRole
    public var ciState: CIState
    /// Checks that finished green (success, skipped or neutral) out of all reported checks.
    public var checksPassed: Int
    public var checksTotal: Int
    public var reviewDecision: String?
    public var updatedAt: Date?
    /// Empty until known: search hits get it from the GraphQL enrichment.
    public var headRefName: String
    /// nil when not fetched (watched-repo listings carry no review threads).
    public var unresolvedThreads: Int?

    public init(
        repo: String,
        number: Int,
        title: String,
        url: URL,
        isDraft: Bool,
        role: PRRole,
        ciState: CIState = .none,
        checksPassed: Int = 0,
        checksTotal: Int = 0,
        reviewDecision: String? = nil,
        updatedAt: Date? = nil,
        headRefName: String = "",
        unresolvedThreads: Int? = nil
    ) {
        self.repo = repo
        self.number = number
        self.title = title
        self.url = url
        self.isDraft = isDraft
        self.role = role
        self.ciState = ciState
        self.checksPassed = checksPassed
        self.checksTotal = checksTotal
        self.reviewDecision = reviewDecision
        self.updatedAt = updatedAt
        self.headRefName = headRefName
        self.unresolvedThreads = unresolvedThreads
    }
}
