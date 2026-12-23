#if DEBUG
import Foundation
import NotchCore

/// The made-up `acme/*` workday behind every README image.
enum StagedFixtures {
    private static let home = "/Users/me/code"

    static func state(for scene: ShotScene, now: Date) -> StagedState {
        var state = StagedState(
            events: events(now: now),
            prs: pullRequests(now: now),
            gitContexts: gitContexts(),
            prLookups: [
                SessionLink.lookupKey(repo: "acme/design-system", branch: "rename-spacing"):
                    .linked(SessionPR(
                        number: 88, url: prURL("design-system", 88), state: .open,
                        ciState: .failing, unresolvedThreads: 2)),
            ]
        )
        switch scene {
        case .agents, .prs, .wings, .approval, .simulator, .shelf, .cleaner:
            state.approvals = [approval(now: now)]
        case .inbox:
            state.approvals = [approval(now: now)]
            state.inboxCompletions = [docsDone(now: now), webappDone(now: now)]
        case .finished:
            state.completions = [docsDone(now: now), webappDone(now: now)]
        case .limitRing:
            // Failing CI would outrank the working avatar inside the ring.
            state.prs = []
        case .limit, .simulatorShutdown, .welcome, .update, .fileActions, .snapZones:
            break
        }
        return state
    }

    static let tokens = [
        "docs": 84_000, "design-system": 212_000, "api": 620_000, "webapp": 1_400_000,
        "mobile": 310_000,
    ]

    static func limits(week: Int, now: Date) -> [AgentLimits] {
        // Fixed clock times, so the labels are the same on every run.
        func window(
            _ kind: LimitWindow.Kind, _ percent: Int, weekday: Int? = nil, hour: Int
        ) -> LimitWindow {
            let start = weekday == nil ? now : now.addingTimeInterval(24 * 3600)
            let reset = Calendar.current.nextDate(
                after: start, matching: DateComponents(hour: hour, minute: 0, weekday: weekday),
                matchingPolicy: .nextTime)
            return LimitWindow(kind: kind, percent: percent, resetsAt: reset ?? start)
        }
        return [
            AgentLimits(
                agent: .claude, fiveHour: window(.fiveHour, 46, hour: 14),
                week: window(.week, week, weekday: 4, hour: 17), readAt: now),
            AgentLimits(
                agent: .codex, fiveHour: window(.fiveHour, 33, hour: 13),
                week: window(.week, 15, weekday: 2, hour: 7), readAt: now),
        ]
    }

    private static func cwd(_ project: String) -> String { "\(home)/\(project)" }

    private static func prURL(_ repo: String, _ number: Int) -> URL {
        URL(string: "https://github.com/acme/\(repo)/pull/\(number)")!
    }

    private static func events(now: Date) -> [(event: HookEvent, at: Date)] {
        func at(_ secondsAgo: TimeInterval) -> Date { now.addingTimeInterval(-secondsAgo) }
        func prompt(_ id: String, _ text: String, agent: ChatAgent = .claude) -> HookEvent {
            HookEvent(
                hookEventName: "UserPromptSubmit", sessionId: id, cwd: cwd(id), prompt: text,
                agent: agent)
        }
        func tool(
            _ id: String, _ name: String, _ input: [String: String], agent: ChatAgent = .claude
        ) -> HookEvent {
            HookEvent(
                hookEventName: "PreToolUse", sessionId: id, cwd: cwd(id), toolName: name,
                toolInput: .object(input.mapValues { .string($0) }), agent: agent)
        }
        return [
            (prompt("docs", "Rewrite the install guide for the new CLI"), at(900)),
            (HookEvent(
                hookEventName: "Stop", sessionId: "docs", cwd: cwd("docs"),
                lastAssistantMessage: "Rewrote the install guide and fixed 3 broken links."),
             at(180)),
            (prompt("design-system", "Rename the spacing tokens to t-shirt sizes"), at(400)),
            (HookEvent(
                hookEventName: "Notification", sessionId: "design-system",
                cwd: cwd("design-system"), notificationType: "agent_needs_input",
                message: "Should spacing.lg stay at 24 or move to 20?"),
             at(40)),
            (prompt("api", "Backfill the invoices table from the ledger"), at(120)),
            (HookEvent(
                hookEventName: "PermissionRequest", sessionId: "api", cwd: cwd("api"),
                toolName: "Bash", toolInput: .object([
                    "command": .string("pnpm db:migrate --env staging"),
                ])),
             at(6)),
            (prompt("webapp", "Add dark mode to the settings page"), at(260)),
            (tool("webapp", "Edit", ["file_path": cwd("webapp") + "/src/settings/ThemeToggle.tsx"]),
             at(4)),
            (prompt("mobile", "Make the checkout tests stop flaking", agent: .codex), at(75)),
            (tool("mobile", "Bash", ["command": "pnpm test --filter checkout"], agent: .codex),
             at(2)),
        ]
    }

    private static func gitContexts() -> [String: GitContext] {
        let branches = [
            "webapp": "feat/dark-mode", "api": "backfill-invoices",
            "design-system": "rename-spacing", "docs": "install-guide",
            "mobile": "fix/flaky-checkout",
        ]
        var contexts: [String: GitContext] = [:]
        for (project, branch) in branches {
            contexts[cwd(project)] = GitContext(
                repoSlug: "acme/\(project)", branch: branch, worktreeRoot: cwd(project),
                isLinkedWorktree: false)
        }
        return contexts
    }

    private static func pullRequests(now: Date) -> [PullRequest] {
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        return [
            PullRequest(
                repo: "acme/webapp", number: 482, title: "Add dark mode to the settings page",
                url: prURL("webapp", 482), isDraft: false, role: .authored, ciState: .passing,
                checksPassed: 18, checksTotal: 18, reviewDecision: "APPROVED", mergeStateStatus: "CLEAN",
                updatedAt: ago(9), headRefName: "feat/dark-mode", unresolvedThreads: 0),
            PullRequest(
                repo: "acme/webapp", number: 479, title: "Cache the avatar images",
                url: prURL("webapp", 479), isDraft: false, role: .authored, ciState: .passing,
                checksPassed: 18, checksTotal: 18, reviewDecision: "REVIEW_REQUIRED",
                mergeStateStatus: "BLOCKED", updatedAt: ago(15), headRefName: "cache-avatars"),
            PullRequest(
                repo: "acme/mobile", number: 1207, title: "Stop the checkout tests from flaking",
                url: prURL("mobile", 1207), isDraft: false, role: .authored, ciState: .failing,
                checksPassed: 15, checksTotal: 18, updatedAt: ago(22),
                headRefName: "fix/flaky-checkout", unresolvedThreads: 2),
            PullRequest(
                repo: "acme/api", number: 131, title: "Paginate the invoices endpoint",
                url: prURL("api", 131), isDraft: false, role: .reviewRequested,
                ciState: .pending, checksPassed: 4, checksTotal: 9, updatedAt: ago(41),
                headRefName: "paginate-invoices"),
            PullRequest(
                repo: "acme/design-system", number: 88, title: "Rename spacing tokens",
                url: prURL("design-system", 88), isDraft: true, role: .authored,
                ciState: .failing, checksPassed: 6, checksTotal: 7, updatedAt: ago(64),
                headRefName: "rename-spacing", unresolvedThreads: 2),
            PullRequest(
                repo: "acme/docs", number: 57, title: "New install guide",
                url: prURL("docs", 57), isDraft: false, role: .watchedRepo, ciState: .passing,
                checksPassed: 5, checksTotal: 5, updatedAt: ago(130), headRefName: "install-guide"),
        ]
    }

    private static func approval(now: Date) -> PendingApproval {
        let input: JSONValue = .object(["command": .string("pnpm db:migrate --env staging")])
        return PendingApproval(
            id: UUID(), sessionId: "api", cwd: cwd("api"), toolName: "Bash",
            summary: ApprovalFormatter.summary(toolName: "Bash", toolInput: input),
            createdAt: now.addingTimeInterval(-6), deadline: now.addingTimeInterval(24))
    }

    private static func webappDone(now: Date) -> Completion {
        Completion(
            sessionId: "webapp", turn: 1, project: "webapp",
            summary: "Dark mode is in. All 214 tests pass.", duration: 312, finishedAt: now,
            focus: FocusTarget(),
            turnDiff: TurnDiffSummary(filesChanged: 6, insertions: 184, deletions: 22))
    }

    private static func docsDone(now: Date) -> Completion {
        Completion(
            sessionId: "docs", turn: 1, project: "docs",
            summary: "Rewrote the install guide and fixed 3 broken links.", duration: 148,
            finishedAt: now.addingTimeInterval(-180), focus: FocusTarget(),
            turnDiff: TurnDiffSummary(filesChanged: 2, insertions: 61, deletions: 40))
    }
}
#endif
