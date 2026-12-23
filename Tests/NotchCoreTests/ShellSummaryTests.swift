import Foundation
import Testing

@testable import NotchCore

@Suite struct HeaderSummaryTests {
    let now = Date(timeIntervalSince1970: 1_000_000)

    func session(_ id: String, _ phase: AgentPhase) -> AgentSession {
        AgentSession(id: id, cwd: "/tmp/\(id)", phase: phase, lastEventAt: now)
    }

    func approval(_ sessionId: String) -> PendingApproval {
        PendingApproval(
            id: UUID(), sessionId: sessionId, cwd: "/tmp/\(sessionId)", toolName: "Bash",
            summary: "ls", createdAt: now, deadline: now.addingTimeInterval(60)
        )
    }

    @Test func noSessionsHasNoParts() {
        #expect(HeaderSummary.parts(sessions: [], approvals: []).isEmpty)
    }

    @Test func idleSessionsHaveNoParts() {
        #expect(HeaderSummary.parts(sessions: [session("a", .idle)], approvals: []).isEmpty)
    }

    @Test func needsYouLeadsWorking() {
        let sessions = [session("a", .waitingForApproval), session("b", .working),
                        session("c", .working)]
        #expect(HeaderSummary.parts(sessions: sessions, approvals: [approval("a")])
            == ["1 needs you", "2 working"])
    }

    @Test func twoApprovalsFromOneSessionCountBoth() {
        let sessions = [session("a", .waitingForApproval)]
        let approvals = [approval("a"), approval("a")]
        #expect(HeaderSummary.parts(sessions: sessions, approvals: approvals) == ["2 need you"])
    }

    @Test func questionPhaseCountsWithoutABrokerEntry() {
        let sessions = [session("a", .needsInput)]
        #expect(HeaderSummary.parts(sessions: sessions, approvals: []) == ["1 needs you"])
    }

    @Test func heldQuestionAndTimedOutApprovalInOtherSessionsCountBoth() {
        let sessions = [session("a", .working), session("b", .waitingForApproval)]
        #expect(HeaderSummary.parts(sessions: sessions, approvals: [approval("a")])
            == ["2 need you"])
    }
}

@Suite struct InboxFeedTests {
    let base = Date(timeIntervalSince1970: 1_000_000)

    func approval(at offset: TimeInterval) -> PendingApproval {
        PendingApproval(
            id: UUID(), sessionId: "s", cwd: "/tmp/app", toolName: "Bash", summary: "ls",
            createdAt: base.addingTimeInterval(offset),
            deadline: base.addingTimeInterval(offset + 60)
        )
    }

    func completion(_ session: String, at offset: TimeInterval) -> Completion {
        Completion(
            sessionId: session, turn: 1, project: "app", summary: nil, duration: 30,
            finishedAt: base.addingTimeInterval(offset), focus: FocusTarget()
        )
    }

    func pr(_ number: Int, role: PRRole = .authored, draft: Bool = false,
            ci: CIState = .failing, updated: TimeInterval? = 0, sha: String? = "a1")
        -> PullRequest {
        PullRequest(
            repo: "o/r", number: number, title: "t", url: URL(string: "https://x.test")!,
            isDraft: draft, role: role, ciState: ci,
            updatedAt: updated.map { base.addingTimeInterval($0) }, headSha: sha
        )
    }

    @Test func dismissedCIHidesOnlyThatPR() {
        var dismissals = CIDismissals()
        dismissals.dismiss(pr(1))
        let items = InboxFeed.items(
            approvals: [], completions: [], prs: [pr(1), pr(2)], ciDismissals: dismissals)
        #expect(items.map(\.id) == ["ci-o/r#2"])
    }

    @Test func failingCISkipsDismissedSeenAndOtherPeoplesPRs() {
        var dismissed = CIDismissals()
        dismissed.dismiss(pr(1))
        var seen = CIDismissals()
        seen.dismiss(pr(2))
        let prs = [
            pr(1), pr(2), pr(3), pr(4, role: .reviewRequested), pr(5, draft: true),
            pr(6, ci: .passing),
        ]
        let failing = InboxFeed.failingCI(in: prs, hiddenBy: dismissed, seen)
        #expect(failing.map(\.number) == [3])
        let pushed = InboxFeed.failingCI(in: [pr(2, sha: "b2")], hiddenBy: dismissed, seen)
        #expect(pushed.map(\.number) == [2])
    }

    @Test func aRefreshWithoutCIStatusKeepsTheLastKnownOne() {
        let before = [pr(1), pr(2, ci: .passing)]
        let fetched = [pr(1, ci: .none, sha: nil), pr(2, sha: "b2"), pr(3, ci: .none, sha: nil)]
        let kept = PRService.keepingKnownStatus(in: fetched, from: before)
        #expect(kept.map(\.ciState) == [.failing, .failing, .none])
        #expect(kept.map(\.headSha) == ["a1", "b2", nil])
        #expect(InboxFeed.failingCI(in: kept, hiddenBy: CIDismissals()).map(\.number) == [1, 2])
    }

    @Test func aRefreshWithoutCIStatusDropsClosedPRsAndLeavesWatchedOnesAlone() {
        let before = [pr(1), pr(2)]
        let watched = pr(2, role: .watchedRepo, ci: .passing, sha: nil)
        #expect(PRService.keepingKnownStatus(in: [watched], from: before) == [watched])
    }

    @Test func dismissedCIReturnsOnANewCommit() {
        var dismissals = CIDismissals()
        dismissals.dismiss(pr(1, sha: "a1"))
        #expect(!dismissals.hides(pr(1, sha: "b2")))
    }

    @Test func dismissedCIStaysHiddenWhenOnlyUpdateTimeMoves() {
        var dismissals = CIDismissals()
        dismissals.dismiss(pr(1, updated: 0))
        #expect(dismissals.hides(pr(1, updated: 600)))
    }

    @Test func dismissedCIStaysHiddenWhenTheSHAIsUnknown() {
        var dismissals = CIDismissals()
        dismissals.dismiss(pr(1, sha: "a1"))
        #expect(dismissals.hides(pr(1, sha: nil)))
        #expect(!CIDismissals().hides(pr(1, sha: nil)))
    }

    @Test func pruneDropsDismissalsForClosedOrPushedPRs() {
        var dismissals = CIDismissals()
        for number in 1...3 { dismissals.dismiss(pr(number)) }
        dismissals.prune(keeping: [pr(1), pr(2, sha: "b2")])
        #expect(dismissals.shaByPR == ["o/r#1": "a1"])
    }

    @Test func ciRerunOnTheSameCommitStaysDismissed() {
        var dismissals = CIDismissals()
        dismissals.dismiss(pr(1))
        dismissals.prune(keeping: [pr(1, ci: .pending)])
        #expect(dismissals.hides(pr(1)))
    }

    @Test func approvalsLeadThenOtherKindsNewestFirst() {
        let old = approval(at: 0)
        let items = InboxFeed.items(
            approvals: [old],
            completions: [completion("s2", at: 20)],
            prs: [pr(1, updated: 10)]
        )
        #expect(items.map(\.id) == ["approval-\(old.id)", "completion-s2", "ci-o/r#1"])
    }

    @Test func clearAllShowsFromTwoCardsThatAreNotApprovals() {
        let one = InboxFeed.items(
            approvals: [approval(at: 0), approval(at: 1)],
            completions: [completion("s1", at: 2)],
            prs: [])
        #expect(!InboxFeed.showsClearAll(one))
        let two = InboxFeed.items(
            approvals: [], completions: [completion("s1", at: 2)], prs: [pr(1)])
        #expect(InboxFeed.showsClearAll(two))
        #expect(!InboxFeed.showsClearAll([]))
    }

    @Test func approvalsOrderByArrivalNotDeadline() {
        let early = PendingApproval(
            id: UUID(), sessionId: "chat", cwd: "/tmp/app", toolName: "Bash", summary: "ls",
            createdAt: base, deadline: base.addingTimeInterval(110))
        let late = PendingApproval(
            id: UUID(), sessionId: "term", cwd: "/tmp/app", toolName: "Bash", summary: "ls",
            createdAt: base.addingTimeInterval(10), deadline: base.addingTimeInterval(40))
        let items = InboxFeed.items(approvals: [late, early], completions: [], prs: [])
        #expect(items.map(\.id) == ["approval-\(early.id)", "approval-\(late.id)"])
    }

    @Test func newerApprovalLandsBelowTheOneBeingRead() {
        let first = approval(at: 0)
        let second = approval(at: 30)
        let items = InboxFeed.items(approvals: [second, first], completions: [], prs: [])
        #expect(items.map(\.id) == ["approval-\(first.id)", "approval-\(second.id)"])
    }

    @Test func onlyOwnReadyFailingPRsCount() {
        let prs = [
            pr(1), pr(2, role: .reviewRequested), pr(3, draft: true), pr(4, ci: .passing),
            pr(5, role: .watchedRepo),
        ]
        let items = InboxFeed.items(approvals: [], completions: [], prs: prs)
        #expect(items.map(\.id) == ["ci-o/r#1"])
    }

    @Test func unknownPRUpdateSortsLast() {
        let items = InboxFeed.items(
            approvals: [], completions: [completion("s", at: -100)], prs: [pr(1, updated: nil)]
        )
        #expect(items.map(\.id) == ["completion-s", "ci-o/r#1"])
    }

    @Test func onlyApprovalsBlock() {
        #expect(InboxItem.approval(approval(at: 0)).isBlocking)
        #expect(!InboxItem.completion(completion("s", at: 0)).isBlocking)
        #expect(!InboxItem.failingCI(pr(1)).isBlocking)
    }

    @Test func completionsKeepOnePerSessionAndCap() {
        var store = InboxCompletions()
        store.add(completion("a", at: 0))
        store.add(completion("a", at: 5))
        #expect(store.entries.map(\.finishedAt) == [base.addingTimeInterval(5)])
        for index in 0..<15 { store.add(completion("s\(index)", at: Double(index))) }
        #expect(store.entries.count == InboxCompletions.capacity)
        #expect(store.entries.last?.sessionId == "s14")
        store.remove(sessionId: "s14")
        #expect(!store.entries.contains { $0.sessionId == "s14" })
    }
}

@Suite struct FocusAppNameTests {
    @Test func namesTheTerminalTheSessionRunsIn() {
        #expect(SessionFocuser.appName(for: FocusTarget(termProgram: "ghostty")) == "Ghostty")
        #expect(SessionFocuser.appName(for: FocusTarget(termProgram: "iTerm.app")) == "iTerm")
    }

    @Test func desktopAndUnknownOpenClaude() {
        let desktop = FocusTarget(hostSessionId: "local_abc", entrypoint: "claude-desktop")
        #expect(SessionFocuser.appName(for: desktop) == "Claude")
        #expect(SessionFocuser.appName(for: FocusTarget(termProgram: "weird")) == "Claude")
    }

    @Test func tmuxWithoutKnownTerminalSaysTmux() {
        let target = FocusTarget(termProgram: "tmux", tmuxPane: "%3")
        #expect(SessionFocuser.appName(for: target) == "tmux")
    }
}
