/// What the collapsed notch's wings show. One activity at a time, highest priority first, so the
/// wings stay one glyph wide; with nothing to show they disappear and the notch matches the
/// hardware. New live sources (now playing, timers) become cases ranked against these.
public enum WingActivity: Equatable, Sendable {
    case session(phase: AgentPhase, count: Int)
    /// Turns that finished moments ago, while their completions are still queued.
    case done(count: Int)
    /// Files waiting on the shelf. The quietest activity: anything an agent does outranks it.
    case shelf(count: Int)

    private static let needsUser: [AgentPhase] = [.waitingForApproval, .needsInput]

    /// `finishedCount` ranks below anything that needs the user and above work in progress:
    /// it lasts seconds, and below .working it would rarely show while other agents run.
    public static func current(
        for sessions: [AgentSession],
        finishedCount: Int = 0,
        shelfCount: Int = 0
    ) -> WingActivity? {
        for phase in needsUser {
            let count = sessions.filter { $0.phase == phase }.count
            if count > 0 { return .session(phase: phase, count: count) }
        }
        if finishedCount > 0 { return .done(count: finishedCount) }
        let working = sessions.filter { $0.phase == .working }.count
        if working > 0 { return .session(phase: .working, count: working) }
        return shelfCount > 0 ? .shelf(count: shelfCount) : nil
    }
}
