import Foundation
import Testing

@testable import NotchCore

private let statuslineInput = #"""
    {"session_id":"abc","model":{"id":"claude-opus-5-5","display_name":"Opus"},
    "context_window":{"used_percentage":8},
    "rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":1738425600},
    "seven_day":{"used_percentage":41.2,"resets_at":1738857600}}}
    """#

@Suite struct ClaudeStatuslineTests {
    let now = Date(timeIntervalSince1970: 1_738_400_000)

    @Test func readsBothWindows() throws {
        let limits = try #require(
            try ClaudeStatusline.planLimits(from: Data(statuslineInput.utf8), now: now)
        )
        #expect(limits.agent == .claude)
        #expect(limits.fiveHour == LimitGauge(
            usedPercent: 23.5,
            resetsAt: Date(timeIntervalSince1970: 1_738_425_600)
        ))
        #expect(limits.weekly?.usedPercent == 41.2)
        #expect(limits.planType == nil)
        #expect(limits.observedAt == now)
    }

    @Test func oneWindowIsEnough() throws {
        let input = #"{"rate_limits":{"seven_day":{"used_percentage":90,"resets_at":1}}}"#
        let limits = try ClaudeStatusline.planLimits(from: Data(input.utf8), now: now)
        #expect(limits?.fiveHour == nil)
        #expect(limits?.weekly?.usedPercent == 90)
    }

    @Test func inputWithoutRateLimitsGivesNil() throws {
        for input in [#"{"session_id":"a"}"#, #"{"rate_limits":{}}"#,
            #"{"rate_limits":{"five_hour":{"resets_at":1}}}"#]
        {
            #expect(try ClaudeStatusline.planLimits(from: Data(input.utf8), now: now) == nil)
        }
    }

    @Test func nonJSONThrows() {
        #expect(throws: (any Error).self) {
            try ClaudeStatusline.planLimits(from: Data("not json".utf8), now: now)
        }
    }
}

@Suite struct PlanLimitsTests {
    let now = Date(timeIntervalSince1970: 1_000_000)

    func limits(fiveHour: Double?, weekly: Double?) -> PlanLimits {
        PlanLimits(
            agent: .claude,
            fiveHour: fiveHour.map { LimitGauge(usedPercent: $0, resetsAt: now + 3600) },
            weekly: weekly.map { LimitGauge(usedPercent: $0, resetsAt: now + 86400) },
            observedAt: now
        )
    }

    @Test func droppingExpiredKeepsOnlyFutureResets() {
        let later = limits(fiveHour: 50, weekly: 50).dropping(expiredAt: now + 7200)
        #expect(later.fiveHour == nil)
        #expect(later.weekly?.usedPercent == 50)
    }
}

@Suite struct LimitReachedReducerTests {
    let now = Date(timeIntervalSince1970: 2_000_000)

    func event(_ name: String, error: String? = nil) -> HookEvent {
        HookEvent(
            hookEventName: name,
            sessionId: "s1",
            cwd: "/tmp/p",
            toolName: name == "PreToolUse" ? "Edit" : nil,
            toolInput: name == "PreToolUse" ? .object(["file_path": .string("/a/Nav.swift")]) : nil,
            prompt: name == "UserPromptSubmit" ? "Update the navigation" : nil,
            error: error
        )
    }

    @Test func rateLimitStopFailureRecordsTheLimitAndLastActivity() throws {
        var sessions: [String: AgentSession] = [:]
        SessionReducer.apply(event("UserPromptSubmit"), to: &sessions, now: now)
        SessionReducer.apply(event("PreToolUse"), to: &sessions, now: now)
        SessionReducer.apply(event("StopFailure", error: "rate_limit"), to: &sessions, now: now)
        let session = try #require(sessions["s1"])
        #expect(session.phase == .idle)
        #expect(session.activity == nil)
        #expect(session.turnStartedAt == nil)
        #expect(session.limitReached == LimitReached(
            at: now,
            lastActivity: ActivityFormatter.label(
                toolName: "Edit",
                toolInput: .object(["file_path": .string("/a/Nav.swift")])
            )
        ))
    }

    @Test func withoutAToolCallThePromptStandsIn() throws {
        var sessions: [String: AgentSession] = [:]
        SessionReducer.apply(event("UserPromptSubmit"), to: &sessions, now: now)
        SessionReducer.apply(event("StopFailure", error: "rate_limit"), to: &sessions, now: now)
        #expect(sessions["s1"]?.limitReached?.lastActivity == "Update the navigation")
    }

    @Test func otherStopFailuresEndTheTurnWithoutALimit() throws {
        var sessions: [String: AgentSession] = [:]
        SessionReducer.apply(event("UserPromptSubmit"), to: &sessions, now: now)
        SessionReducer.apply(event("StopFailure", error: "server_error"), to: &sessions, now: now)
        let session = try #require(sessions["s1"])
        #expect(session.phase == .idle)
        #expect(session.limitReached == nil)
    }

    @Test func nextPromptClearsTheLimit() throws {
        var sessions: [String: AgentSession] = [:]
        SessionReducer.apply(event("StopFailure", error: "rate_limit"), to: &sessions, now: now)
        #expect(sessions["s1"]?.limitReached != nil)
        SessionReducer.apply(event("UserPromptSubmit"), to: &sessions, now: now)
        #expect(sessions["s1"]?.limitReached == nil)
    }

    @Test func stopFailureDecodesItsErrorField() throws {
        let json = #"{"hook_event_name":"StopFailure","session_id":"s","cwd":"/","#
            + #""error":"rate_limit"}"#
        #expect(try HookEvent.decode(Data(json.utf8)).error == "rate_limit")
    }
}

@Suite struct StatuslinePlanTests {
    let now = Date(timeIntervalSince1970: 1_797_508_800)

    func report(planAt sampled: Date?) -> UsageReport {
        let plan = sampled.map {
            PlanUsage(sampledAt: $0, fiveHourPercent: 10, sevenDayPercent: 20)
        }
        let summary = UsageSummary.make(entries: [], hits: [], plan: plan, now: now)
        return UsageReport(summary: summary, problems: [])
    }

    func limits(at observed: Date, agent: UsageAgent = .claude) -> PlanLimits {
        PlanLimits(
            agent: agent,
            fiveHour: LimitGauge(usedPercent: 99.7, resetsAt: nil),
            weekly: nil,
            observedAt: observed)
    }

    @Test func newerStatuslineLimitsReplaceThePlanFile() {
        let plan = report(planAt: now - 600).preferring(limits(at: now), now: now).summary.plan
        #expect(plan == PlanUsage(sampledAt: now, fiveHourPercent: 99, sevenDayPercent: nil))
    }

    @Test func statuslineLimitsFillInWithoutAPlanFile() {
        let plan = report(planAt: nil).preferring(limits(at: now), now: now).summary.plan
        #expect(plan?.fiveHourPercent == 99)
    }

    @Test func resetWindowsDropOutOfTheStatuslinePlan() {
        let gauge = { (reset: Date) in LimitGauge(usedPercent: 99.7, resetsAt: reset) }
        let mixed = PlanLimits(
            agent: .claude, fiveHour: gauge(now - 60), weekly: gauge(now + 60),
            observedAt: now - 600)
        let plan = report(planAt: nil).preferring(mixed, now: now).summary.plan
        #expect(plan == PlanUsage(sampledAt: now - 600, fiveHourPercent: nil, sevenDayPercent: 99))
        let allReset = PlanLimits(
            agent: .claude, fiveHour: gauge(now - 60), weekly: nil, observedAt: now - 600)
        let base = report(planAt: now - 3600)
        #expect(base.preferring(allReset, now: now) == base)
    }

    @Test func olderOrCodexLimitsLeaveThePlanFile() {
        let base = report(planAt: now)
        #expect(base.preferring(limits(at: now - 1), now: now) == base)
        #expect(base.preferring(limits(at: now + 1, agent: .codex), now: now) == base)
        #expect(base.preferring(nil, now: now) == base)
    }
}
