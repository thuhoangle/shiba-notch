import Foundation
import NotchCore
import Testing

struct WingActivityTests {
    private func session(_ id: String, _ phase: AgentPhase) -> AgentSession {
        AgentSession(
            id: id, cwd: "/tmp/\(id)", phase: phase, lastEventAt: Date(timeIntervalSince1970: 0)
        )
    }

    @Test func noSessionsShowsNoWings() {
        #expect(WingActivity.current(for: []) == nil)
    }

    @Test func idleAndEndedSessionsShowNoWings() {
        let sessions = [session("a", .idle), session("b", .ended)]
        #expect(WingActivity.current(for: sessions) == nil)
    }

    @Test func approvalOutranksInputAndWork() {
        let sessions = [
            session("a", .working), session("b", .needsInput),
            session("c", .waitingForApproval), session("d", .waitingForApproval),
        ]
        let expected = WingActivity.session(phase: .waitingForApproval, count: 2)
        #expect(WingActivity.current(for: sessions) == expected)
    }

    @Test func inputOutranksWork() {
        let sessions = [session("a", .working), session("b", .needsInput)]
        #expect(WingActivity.current(for: sessions) == .session(phase: .needsInput, count: 1))
    }

    @Test func workingCountsOnlyWorkingSessions() {
        let sessions = [session("a", .working), session("b", .working), session("c", .idle)]
        #expect(WingActivity.current(for: sessions) == .session(phase: .working, count: 2))
    }
}

struct WingDoneTests {
    private func session(_ id: String, _ phase: AgentPhase) -> AgentSession {
        AgentSession(
            id: id, cwd: "/tmp/\(id)", phase: phase, lastEventAt: Date(timeIntervalSince1970: 0)
        )
    }

    @Test func doneOutranksWorking() {
        let sessions = [session("a", .working), session("b", .idle)]
        #expect(WingActivity.current(for: sessions, finishedCount: 2) == .done(count: 2))
    }

    @Test func approvalAndInputOutrankDone() {
        let approval = [session("a", .waitingForApproval)]
        let input = [session("b", .needsInput)]
        #expect(WingActivity.current(for: approval, finishedCount: 1)
            == .session(phase: .waitingForApproval, count: 1))
        #expect(WingActivity.current(for: input, finishedCount: 1)
            == .session(phase: .needsInput, count: 1))
    }

    @Test func doneShowsWithNoSessionsLeft() {
        #expect(WingActivity.current(for: [], finishedCount: 1) == .done(count: 1))
    }

    @Test func shelfShowsOnlyWhenNothingElseDoes() {
        #expect(WingActivity.current(for: [], shelfCount: 3) == .shelf(count: 3))
        #expect(WingActivity.current(for: [session("a", .idle)], shelfCount: 1) == .shelf(count: 1))
        #expect(WingActivity.current(for: [], shelfCount: 0) == nil)
    }

    @Test func workAndFinishedTurnsOutrankTheShelf() {
        let working = [session("a", .working)]
        #expect(WingActivity.current(for: working, shelfCount: 4)
            == .session(phase: .working, count: 1))
        #expect(WingActivity.current(for: [], finishedCount: 1, shelfCount: 4) == .done(count: 1))
    }
}
