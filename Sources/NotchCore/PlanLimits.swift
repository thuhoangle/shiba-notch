import Foundation

/// One rate-limit window as a live gauge: how much is used and when it starts over.
public struct LimitGauge: Codable, Sendable, Equatable {
    /// 0 to 100.
    public var usedPercent: Double
    public var resetsAt: Date?
    /// Length of the window when the source states it (Codex: 300 and 10080).
    public var windowMinutes: Int?

    public init(usedPercent: Double, resetsAt: Date?, windowMinutes: Int? = nil) {
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
        self.windowMinutes = windowMinutes
    }
}

public enum UsageAgent: String, Codable, Sendable, Equatable {
    case claude
    case codex
}

/// An agent's 5-hour and weekly limits as last reported, with reset times. For Claude this
/// comes from the statusLine input; `PlanUsage` is the desktop app's percent-only record.
public struct PlanLimits: Codable, Sendable, Equatable {
    public var agent: UsageAgent
    public var fiveHour: LimitGauge?
    public var weekly: LimitGauge?
    /// Codex reports it (`plus`, `pro`, `team`); Claude's statusLine input does not.
    public var planType: String?
    public var observedAt: Date

    public init(
        agent: UsageAgent,
        fiveHour: LimitGauge?,
        weekly: LimitGauge?,
        planType: String? = nil,
        observedAt: Date
    ) {
        self.agent = agent
        self.fiveHour = fiveHour
        self.weekly = weekly
        self.planType = planType
        self.observedAt = observedAt
    }

    /// Drops windows whose reset time has passed: their percentage no longer applies.
    /// Claude Code does the same before it writes the statusLine input.
    public func dropping(expiredAt now: Date) -> PlanLimits {
        var copy = self
        copy.fiveHour = Self.live(fiveHour, now: now)
        copy.weekly = Self.live(weekly, now: now)
        return copy
    }

    private static func live(_ gauge: LimitGauge?, now: Date) -> LimitGauge? {
        guard let gauge else { return nil }
        if let resetsAt = gauge.resetsAt, resetsAt <= now { return nil }
        return gauge
    }
}

/// A turn that ended on a rate limit (`StopFailure` with `error: "rate_limit"`). The hook input
/// has no reset time; it comes from `UsageSummary.limits` once the transcripts are re-read.
public struct LimitReached: Codable, Sendable, Equatable {
    public var at: Date
    /// The tool label or message the session showed when it stopped ("Was: …").
    public var lastActivity: String?

    public init(at: Date, lastActivity: String?) {
        self.at = at
        self.lastActivity = lastActivity
    }
}

/// Reads `rate_limits` from the JSON Claude Code pipes to a statusLine command.
/// Field list: https://code.claude.com/docs/en/statusline (`rate_limits.five_hour`,
/// `.seven_day`, each `used_percentage` 0–100 and `resets_at` in Unix epoch seconds).
public enum ClaudeStatusline {
    private struct Input: Decodable {
        let rateLimits: RateLimits?
        enum CodingKeys: String, CodingKey { case rateLimits = "rate_limits" }
    }

    private struct RateLimits: Decodable {
        let fiveHour: Window?
        let sevenDay: Window?
        enum CodingKeys: String, CodingKey {
            case fiveHour = "five_hour"
            case sevenDay = "seven_day"
        }
    }

    private struct Window: Decodable {
        let usedPercentage: Double?
        let resetsAt: Double?
        enum CodingKeys: String, CodingKey {
            case usedPercentage = "used_percentage"
            case resetsAt = "resets_at"
        }

        var gauge: LimitGauge? {
            guard let usedPercentage else { return nil }
            return LimitGauge(
                usedPercent: usedPercentage,
                resetsAt: resetsAt.map(Date.init(timeIntervalSince1970:))
            )
        }
    }

    /// nil when the input has no usable window: API-key users, or before the first response.
    /// Throws only for input that is not a JSON object.
    public static func planLimits(from data: Data, now: Date) throws -> PlanLimits? {
        let input = try JSONDecoder().decode(Input.self, from: data)
        let fiveHour = input.rateLimits?.fiveHour?.gauge
        let weekly = input.rateLimits?.sevenDay?.gauge
        guard fiveHour != nil || weekly != nil else { return nil }
        return PlanLimits(agent: .claude, fiveHour: fiveHour, weekly: weekly, observedAt: now)
    }
}
