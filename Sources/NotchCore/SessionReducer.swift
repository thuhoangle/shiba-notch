import Foundation

public enum SessionReducer {
    static let messageLimit = 140

    /// Folds one hook event into the per-session state, keyed by `session_id`.
    public static func apply(
        _ event: HookEvent,
        to sessions: inout [String: AgentSession],
        now: Date
    ) {
        // SessionEnd removes the row regardless of what phase() returns for it.
        if event.hookEventName == "SessionEnd" {
            sessions.removeValue(forKey: event.sessionId)
            return
        }
        let existing = sessions[event.sessionId]
        let nextPhase = phase(after: event, current: existing?.phase)
        var session = existing ?? AgentSession(
            id: event.sessionId,
            cwd: event.cwd,
            phase: nextPhase ?? .working,
            lastEventAt: now
        )
        session.cwd = event.cwd
        session.lastEventAt = now
        if let nextPhase {
            session.phase = nextPhase
        }
        if let message = displayMessage(for: event) {
            session.lastMessage = message
        }
        updateLimitReached(&session, for: event, now: now)
        updateActivity(&session, for: event, phase: nextPhase, now: now)
        updateTurnStart(&session, for: event, now: now)
        if let focus = event.focus {
            session.focus = session.focus.merged(with: focus)
        }
        sessions[event.sessionId] = session
    }

    /// Which phase a session is in after `event`; nil keeps the current phase.
    public static func phase(after event: HookEvent, current: AgentPhase?) -> AgentPhase? {
        switch event.hookEventName {
        // PreToolUse fires before the permission check, so it clears a wait answered elsewhere.
        case "UserPromptSubmit", "PreToolUse": .working
        case "PermissionRequest": .waitingForApproval
        // StopFailure replaces Stop when the turn ends on an API error, such as a plan limit.
        case "Stop", "StopFailure": .idle
        case "SessionEnd": .ended
        case "Notification": phase(forNotification: event.notificationType)
        default: nil
        }
    }

    private static func phase(forNotification type: String?) -> AgentPhase? {
        switch type {
        case "permission_prompt": .waitingForApproval
        case "agent_needs_input", "elicitation_dialog", "elicitation_url_dialog": .needsInput
        case "idle_prompt": .idle
        default: nil
        }
    }

    /// Drops sessions with no event for `maxIdle` seconds (a crashed CLI never sends SessionEnd).
    public static func prune(
        _ sessions: inout [String: AgentSession],
        now: Date,
        maxIdle: TimeInterval
    ) {
        sessions = sessions.filter { now.timeIntervalSince($0.value.lastEventAt) <= maxIdle }
    }

    private static func updateActivity(
        _ session: inout AgentSession,
        for event: HookEvent,
        phase: AgentPhase?,
        now: Date
    ) {
        if event.hookEventName == "PreToolUse" {
            guard let toolName = event.toolName, !toolName.isEmpty else { return }
            let input = event.toolInput
            session.activity = ActivityFormatter.label(toolName: toolName, toolInput: input)
            session.activityAt = now
            return
        }
        // An interrupted turn sends no Stop, so a new prompt or a wait for the user also ends
        // the old tool call; otherwise its label would hide the newer message.
        let endsToolCall = event.hookEventName == "UserPromptSubmit"
            || phase == .idle || phase == .needsInput
        if endsToolCall {
            session.activity = nil
            session.activityAt = nil
        }
    }

    // Runs before updateActivity clears the tool label, so the card can say what was going on.
    private static func updateLimitReached(
        _ session: inout AgentSession,
        for event: HookEvent,
        now: Date
    ) {
        switch event.hookEventName {
        case "StopFailure" where event.error == "rate_limit":
            session.limitReached = LimitReached(
                at: now,
                lastActivity: session.activity ?? session.lastMessage
            )
        case "UserPromptSubmit":
            session.limitReached = nil
        default:
            break
        }
    }

    // PreToolUse also means .working, but only a prompt starts a turn. Clearing on Stop keeps
    // a second Stop for the same prompt (a blocking Stop hook) from reporting the turn twice.
    private static func updateTurnStart(
        _ session: inout AgentSession,
        for event: HookEvent,
        now: Date
    ) {
        switch event.hookEventName {
        case "UserPromptSubmit": session.turnStartedAt = now
        case "Stop", "StopFailure": session.turnStartedAt = nil
        default: break
        }
    }

    private static func displayMessage(for event: HookEvent) -> String? {
        let raw: String?
        switch event.hookEventName {
        case "Notification": raw = event.message
        case "Stop": raw = event.lastAssistantMessage
        case "UserPromptSubmit": raw = event.prompt
        default: raw = nil
        }
        guard let raw else { return nil }
        let line = TextClip.collapseWhitespace(raw)
        guard !line.isEmpty else { return nil }
        return TextClip.truncateAtWord(line, limit: messageLimit)
    }
}

public enum ApprovalFormatter {
    static let summaryLimit = 120
    static let preferredGenericKeys = ["pattern", "query", "description", "prompt", "path"]

    /// One-line, human-readable description of what the tool wants to do.
    public static func summary(toolName: String, toolInput: JSONValue?) -> String {
        let text: String
        switch toolName {
        case "Bash":
            text = bashSummary(toolInput) ?? toolName
        case "Edit", "MultiEdit", "NotebookEdit":
            text = fileSummary(verb: "Edit", input: toolInput) ?? toolName
        case "Write":
            text = fileSummary(verb: "Write", input: toolInput) ?? toolName
        case "WebFetch":
            text = urlSummary(toolInput) ?? toolName
        default:
            text = mcpSummary(toolName) ?? genericSummary(toolName: toolName, input: toolInput)
        }
        return TextClip.truncate(TextClip.collapseWhitespace(text), limit: summaryLimit)
    }

    /// The approval banner's question, phrased with the tool's verb.
    public static func prompt(toolName: String) -> String {
        switch toolName {
        case "Bash": return "Run this command?"
        case "Edit", "MultiEdit", "NotebookEdit": return "Edit this file?"
        case "Write": return "Write this file?"
        case "Read": return "Read this file?"
        case "WebFetch": return "Fetch this page?"
        case "WebSearch": return "Search the web?"
        default: break
        }
        let name = mcpParts(toolName).map { String($0.tool) } ?? toolName
        return "Use \(name)?"
    }

    static func nonEmptyString(_ value: JSONValue?) -> String? {
        guard let string = value?.stringValue else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func bashSummary(_ input: JSONValue?) -> String? {
        guard let command = nonEmptyString(input?["command"]) else { return nil }
        let firstLine = command.split(whereSeparator: \.isNewline).first.map(String.init)
        return firstLine ?? command
    }

    private static func fileSummary(verb: String, input: JSONValue?) -> String? {
        let path = nonEmptyString(input?["file_path"]) ?? nonEmptyString(input?["notebook_path"])
        guard let path else { return nil }
        let name = URL(fileURLWithPath: path).lastPathComponent
        return "\(verb) \(name.isEmpty ? path : name)"
    }

    private static func urlSummary(_ input: JSONValue?) -> String? {
        guard let raw = nonEmptyString(input?["url"]) else { return nil }
        guard let components = URLComponents(string: raw), let host = components.host,
            !host.isEmpty
        else { return withoutSchemeAndUserInfo(raw) }
        return host + components.path
    }

    // Unparsable URLs are shown raw, so drop credentials the same way the parsed path does.
    private static func withoutSchemeAndUserInfo(_ raw: String) -> String {
        let authorityStart = raw.range(of: "://")?.upperBound ?? raw.startIndex
        let authorityEnd = raw[authorityStart...].firstIndex(of: "/") ?? raw.endIndex
        let authority = raw[authorityStart..<authorityEnd]
        guard let at = authority.lastIndex(of: "@") else {
            return String(raw[authorityStart...])
        }
        return String(raw[raw.index(after: at)...])
    }

    private static func mcpSummary(_ toolName: String) -> String? {
        guard let parts = mcpParts(toolName) else { return nil }
        return "\(parts.server): \(parts.tool)"
    }

    /// Splits `mcp__server__tool`; nil for built-in tools and malformed names.
    static func mcpParts(_ toolName: String) -> (server: Substring, tool: Substring)? {
        let prefix = "mcp__"
        guard toolName.hasPrefix(prefix) else { return nil }
        let rest = toolName.dropFirst(prefix.count)
        guard let separator = rest.range(of: "__") else { return nil }
        let server = rest[..<separator.lowerBound]
        let tool = rest[separator.upperBound...]
        guard !server.isEmpty, !tool.isEmpty else { return nil }
        return (server, tool)
    }

    private static func genericSummary(toolName: String, input: JSONValue?) -> String {
        guard case .object(let fields) = input else { return toolName }
        // JSONValue objects lose payload order, so try the keys that best describe the call
        // first, then sorted keys so the same input always gives the same summary.
        let rest = fields.keys.sorted().filter { !preferredGenericKeys.contains($0) }
        for key in preferredGenericKeys + rest {
            if let value = nonEmptyString(fields[key]) {
                return "\(toolName) \(value)"
            }
        }
        return toolName
    }
}

enum TextClip {
    static let ellipsis = "…"

    static func collapseWhitespace(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Hard cut; the result including the ellipsis is at most `limit` characters.
    static func truncate(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit - 1)) + ellipsis
    }

    /// Cuts at the last space that fits; falls back to a hard cut for one long word.
    static func truncateAtWord(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let head = text.prefix(limit - 1)
        if text[head.endIndex].isWhitespace {
            return head.trimmingCharacters(in: .whitespaces) + ellipsis
        }
        guard let space = head.lastIndex(of: " "), space > head.startIndex else {
            return String(head) + ellipsis
        }
        let cut = head[..<space].trimmingCharacters(in: .whitespaces)
        return cut + ellipsis
    }
}
