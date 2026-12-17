import Foundation

/// The stdin payload Claude Code sends to a command hook.
/// Field list: https://code.claude.com/docs/en/hooks.md (only the ones the notch uses).
public struct HookEvent: Codable, Sendable, Equatable {
    public let hookEventName: String
    public let sessionId: String
    public let cwd: String
    public let toolName: String?
    public let toolInput: JSONValue?
    public let notificationType: String?
    public let message: String?
    public let prompt: String?
    public let lastAssistantMessage: String?
    public let reason: String?
    /// StopFailure only: why the turn ended, such as `rate_limit`.
    public let error: String?
    public let focus: FocusTarget?

    enum CodingKeys: String, CodingKey {
        case hookEventName = "hook_event_name"
        case sessionId = "session_id"
        case cwd
        case toolName = "tool_name"
        case toolInput = "tool_input"
        case notificationType = "notification_type"
        case message
        case prompt
        case lastAssistantMessage = "last_assistant_message"
        case reason
        case error
        case focus
    }

    public init(
        hookEventName: String,
        sessionId: String,
        cwd: String,
        toolName: String? = nil,
        toolInput: JSONValue? = nil,
        notificationType: String? = nil,
        message: String? = nil,
        prompt: String? = nil,
        lastAssistantMessage: String? = nil,
        reason: String? = nil,
        error: String? = nil,
        focus: FocusTarget? = nil
    ) {
        self.hookEventName = hookEventName
        self.sessionId = sessionId
        self.cwd = cwd
        self.toolName = toolName
        self.toolInput = toolInput
        self.notificationType = notificationType
        self.message = message
        self.prompt = prompt
        self.lastAssistantMessage = lastAssistantMessage
        self.reason = reason
        self.error = error
        self.focus = focus
    }

    public static func decode(_ data: Data) throws -> HookEvent {
        try JSONDecoder().decode(HookEvent.self, from: data)
    }
}
