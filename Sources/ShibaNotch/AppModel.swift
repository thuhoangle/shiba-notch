import AppKit
import NotchCore
import Observation
import os

@MainActor
@Observable
final class AppModel {
    private(set) var approvals: [PendingApproval] = []
    private(set) var prs: [PullRequest] = []
    private(set) var prError: String?
    private(set) var configError: String?
    private(set) var hotKeyError: String?
    private(set) var config: NotchConfig = .default
    private var sessionsByID: [String: AgentSession] = [:]
    var completions = CompletionQueue()
    var alertsEnabled = !UserDefaults.standard.bool(forKey: AppModel.alertsDisabledKey) {
        didSet { UserDefaults.standard.set(!alertsEnabled, forKey: Self.alertsDisabledKey) }
    }
    var gitContexts: [String: GitContext] = [:]
    var prLookups: [String: PRLinkState] = [:]
    var usage: UsageReport?
    /// The 5-hour and weekly limits from the latest statusLine report (hooks/statusline-tee.sh).
    private(set) var claudeLimits: PlanLimits?
    @ObservationIgnored let gitResolver = GitContextResolver(runner: ProcessRunner())
    @ObservationIgnored var prLookup: PRLookup?
    @ObservationIgnored let usageStore = UsageStore()
    @ObservationIgnored var usageRefresh: Task<Void, Never>?
    @ObservationIgnored var usageTimer: Task<Void, Never>?
    @ObservationIgnored var usageRefreshQueued = false
    @ObservationIgnored var usageRefreshedAt: Date?
    let cleaner = CleanerModel()

    @ObservationIgnored var onNewBanner: (() -> Void)?
    @ObservationIgnored var onBannerCleared: (() -> Void)?
    @ObservationIgnored var isPanelExpanded: () -> Bool = { false }
    @ObservationIgnored var completionExpiryTask: Task<Void, Never>?
    @ObservationIgnored var onFocused: (() -> Void)?
    @ObservationIgnored var onOpenSettings: (() -> Void)?

    @ObservationIgnored private var broker: ApprovalBroker?
    @ObservationIgnored private var server: HookServer?
    @ObservationIgnored private var serverApprovalWindow: Int?
    @ObservationIgnored private var approvalTask: Task<Void, Never>?
    @ObservationIgnored private var prTask: Task<Void, Never>?
    @ObservationIgnored private var pruneTask: Task<Void, Never>?

    private static let pruneInterval: Duration = .seconds(60)
    private static let maxIdle: TimeInterval = 30 * 60
    private static let minimumPRRefreshSeconds = 30
    static let alertsDisabledKey = "completionAlertsDisabled"
    private static let tmuxCandidates = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux"]
    nonisolated private static let log = Logger(subsystem: "dev.shiba.notch", category: "focus")

    /// Sessions that need the user come first; the id tiebreak keeps rows from reshuffling
    /// on every hook event.
    var sessions: [AgentSession] {
        sessionsByID.values
            .filter { $0.phase != .ended }
            .sorted { (Self.rank($0.phase), $0.id) < (Self.rank($1.phase), $1.id) }
    }

    var wingActivity: WingActivity? {
        WingActivity.current(for: sessions, finishedCount: completions.entries.count)
    }

    var banner: NotchBanner? {
        NotchBanner.current(
            approvals: approvals, completions: completions, alertsEnabled: alertsEnabled)
    }

    private static func rank(_ phase: AgentPhase) -> Int {
        switch phase {
        case .waitingForApproval: 0
        case .needsInput: 1
        case .working: 2
        case .idle: 3
        case .ended: 4
        }
    }

    /// Throws when the hook server cannot bind its socket (usually another instance is running).
    func start() throws {
        loadConfig()
        let broker = ApprovalBroker()
        let server = HookServer(
            socketURL: NotchPaths.socketURL,
            broker: broker,
            approvalWindow: .seconds(config.approvalWindowSeconds),
            onEvent: { [weak self] event in await self?.handle(event) },
            onStatusline: { [weak self] limits in await self?.setClaudeLimits(limits) },
            snapshot: { [weak self] in await self?.snapshot() ?? Data() }
        )
        try server.start()
        self.broker = broker
        self.server = server
        serverApprovalWindow = config.approvalWindowSeconds
        subscribe(to: broker)
        connectCleaner()
        startPRPolling()
        startPruning()
        startUsagePolling()
    }

    func shutdown() async {
        approvalTask?.cancel()
        prTask?.cancel()
        pruneTask?.cancel()
        usageTimer?.cancel()
        usageRefresh?.cancel()
        completionExpiryTask?.cancel()
        await broker?.cancelAll()
        server?.stop()
    }

    func decide(id: UUID, decision: ApprovalDecision) {
        guard let broker else { return }
        let approval = approvals.first { $0.id == id }
        Task {
            // A request the deadline already passed back to Claude's own prompt is not ours
            // to answer, and its session must keep reading as waiting.
            let accepted = await broker.resolve(id: id, decision: decision)
            guard accepted, decision != .passthrough, let approval else { return }
            // Asked of the broker, not of `approvals`, which can lag one update behind.
            let stillWaiting = await broker.pending().contains {
                $0.sessionId == approval.sessionId
            }
            if !stillWaiting { markAnswered(approval) }
        }
    }

    /// Brings up the app (and tmux pane) the session runs in, then collapses the notch.
    func focus(sessionID: String) {
        guard let session = sessionsByID[sessionID] else { return }
        focus(target: session.focus)
    }

    func focus(target: FocusTarget) {
        switch SessionFocuser.action(for: target) {
        case let .openURL(url):
            if !NSWorkspace.shared.open(url) {
                Self.log.error("Could not open \(url.absoluteString, privacy: .public)")
            }
        case let .tmux(pane, app):
            switchTmuxClient(to: pane)
            if let app { activate(app) }
        case let .activate(app):
            activate(app)
        }
        onFocused?()
    }

    func openSettings() {
        onOpenSettings?()
    }

    /// Hook input reaches tmux only as one argv element, already validated by SessionFocuser.
    private func switchTmuxClient(to pane: String) {
        guard let path = Self.tmuxCandidates.first(where: {
            FileManager.default.isExecutableFile(atPath: $0)
        }) else {
            Self.log.error("tmux not found in \(Self.tmuxCandidates, privacy: .public)")
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["switch-client", "-t", pane]
        process.terminationHandler = { finished in
            guard finished.terminationStatus != 0 else { return }
            let status = finished.terminationStatus
            Self.log.error("tmux switch-client -t \(pane, privacy: .public) exited \(status)")
        }
        do {
            try process.run()
        } catch {
            Self.log.error("Could not run tmux: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// An accessory app's NSRunningApplication.activate() is often refused under cooperative
    /// activation; openApplication with activates = true brings a running app forward reliably.
    private func activate(_ app: FocusApp) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID)
        else {
            Self.log.error("\(app.bundleID, privacy: .public) is not installed")
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
            guard let error else { return }
            let failure = "Could not activate \(app.name): \(error.localizedDescription)"
            Self.log.error("\(failure, privacy: .public)")
        }
    }

    /// Claude Code sends no hook event between the answer and its next tool call, so without
    /// this the session would read "Waiting for approval" after the user already answered.
    /// Claude continues after a deny too, hence .working for both answers.
    private func markAnswered(_ approval: PendingApproval) {
        guard sessionsByID[approval.sessionId]?.phase == .waitingForApproval else { return }
        sessionsByID[approval.sessionId]?.phase = .working
    }

    /// The hook server's approval window is fixed at launch; only PR settings apply live.
    func reloadConfig() {
        loadConfig()
        startPRPolling()
    }

    func reportHotKeyFailure(_ error: any Error) {
        hotKeyError = "Ctrl+Option+Space is unavailable (\(error)). Hover the notch instead."
    }

    func snapshot() -> Data {
        let state = Snapshot(sessions: sessions, approvals: approvals, prs: prs)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            return try encoder.encode(state)
        } catch {
            return Data(#"{"error":"snapshot encoding failed: \#(error)"}"#.utf8)
        }
    }

    private func setClaudeLimits(_ limits: PlanLimits) {
        claudeLimits = limits
        usage = usage?.preferring(limits, now: Date())
    }

    private func handle(_ event: HookEvent) {
        let now = Date()
        let before = sessionsByID[event.sessionId]
        SessionReducer.apply(event, to: &sessionsByID, now: now)
        noteCompletion(for: event, before: before, now: now)
        if event.hookEventName == "StopFailure" { refreshUsage() }
        Task { await refreshGitContext(for: event) }
    }

    private func loadConfig() {
        var problems: [String] = []
        do {
            config = try NotchConfig.load()
        } catch {
            problems.append("Config at \(NotchConfig.fileURL.path) is invalid: "
                + "\(Self.describe(error)). Keeping the last valid settings.")
        }
        if config.prRefreshSeconds < Self.minimumPRRefreshSeconds {
            problems.append("prRefreshSeconds must be at least \(Self.minimumPRRefreshSeconds); "
                + "using \(Self.minimumPRRefreshSeconds).")
            config.prRefreshSeconds = Self.minimumPRRefreshSeconds
        }
        if config.approvalWindowSeconds < 1 {
            problems.append("approvalWindowSeconds must be at least 1; using the default "
                + "\(NotchConfig.default.approvalWindowSeconds).")
            config.approvalWindowSeconds = NotchConfig.default.approvalWindowSeconds
        }
        if let serverApprovalWindow, serverApprovalWindow != config.approvalWindowSeconds {
            problems.append("approvalWindowSeconds change applies after relaunching ShibaNotch.")
        }
        configError = problems.isEmpty ? nil : problems.joined(separator: "\n")
    }

    /// DecodingError's localizedDescription drops the key path, which is what the user needs.
    private static func describe(_ error: any Error) -> String {
        guard let decoding = error as? DecodingError else { return error.localizedDescription }
        let context: DecodingError.Context
        switch decoding {
        case let .typeMismatch(_, ctx), let .valueNotFound(_, ctx), let .keyNotFound(_, ctx),
             let .dataCorrupted(ctx):
            context = ctx
        @unknown default:
            return error.localizedDescription
        }
        let path = context.codingPath.map(\.stringValue).joined(separator: ".")
        return path.isEmpty ? context.debugDescription : "\(path): \(context.debugDescription)"
    }

    private func subscribe(to broker: ApprovalBroker) {
        let changes = broker.changes
        approvalTask = Task { [weak self] in
            for await list in changes {
                self?.receive(list)
            }
        }
    }

    private func receive(_ list: [PendingApproval]) {
        let known = Set(approvals.map(\.id))
        let hasNew = list.contains { !known.contains($0.id) }
        let wasEmpty = approvals.isEmpty
        approvals = list.sorted { $0.deadline < $1.deadline }
        if hasNew {
            completions.approvalArrived()
            onNewBanner?()
        } else if list.isEmpty, !wasEmpty {
            onBannerCleared?()
        }
    }

    private func startPRPolling() {
        prTask?.cancel()
        guard let ghPath = PRService.locateGH() else {
            prError = "gh not found, install with brew install gh"
            prs = []
            prLookup = nil
            return
        }
        let service = PRService(runner: ProcessRunner(), ghPath: ghPath)
        let repos = config.watchedRepos
        let interval = Duration.seconds(config.prRefreshSeconds)
        prLookup = PRLookup(
            runner: ProcessRunner(), ghPath: ghPath, ttl: TimeInterval(config.prRefreshSeconds))
        prTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshPRs(service: service, repos: repos)
                await self?.lookUpUnmatchedPRs()
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    return
                }
            }
        }
    }

    private func refreshPRs(service: PRService, repos: [String]) async {
        do {
            let fetched = try await service.fetch(watchedRepos: repos)
            guard !Task.isCancelled else { return }
            prs = fetched
            prError = nil
        } catch {
            guard !Task.isCancelled else { return }
            if case let .partial(pullRequests, _)? = error as? PRServiceError {
                prs = pullRequests
            }
            prError = "Could not load pull requests: \(error.localizedDescription)"
        }
    }

    private func startPruning() {
        pruneTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: Self.pruneInterval)
                } catch {
                    return
                }
                self?.prune()
            }
        }
    }

    private func prune() {
        SessionReducer.prune(&sessionsByID, now: Date(), maxIdle: Self.maxIdle)
        pruneGitContexts()
    }
}

private struct Snapshot: Encodable {
    let sessions: [AgentSession]
    let approvals: [PendingApproval]
    let prs: [PullRequest]
}
