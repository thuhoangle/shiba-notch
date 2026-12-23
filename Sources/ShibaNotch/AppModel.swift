import AppKit
import NotchCore
import Observation
import os

@MainActor
@Observable
final class AppModel {
    private(set) var approvals: [PendingApproval] = [] {
        didSet { refreshCollapsedNotch() }
    }
    private(set) var prs: [PullRequest] = [] {
        didSet { if prs != oldValue { refreshCollapsedNotch() } }
    }
    /// False until the first gh fetch answers, so the PRs tab does not claim there are none.
    private(set) var prsLoaded = false
    private(set) var prsRefreshing = false
    private(set) var prError: String?
    private(set) var configError: String?
    private(set) var hotKeyError: String?
    private(set) var config: NotchConfig = .default
    private var sessionsByID: [String: AgentSession] = [:] {
        didSet { refreshCollapsedNotch() }
    }
    var completions = CompletionQueue() {
        didSet { refreshCollapsedNotch() }
    }
    // Stored rather than derived from `sessions`: every hook event rewrites `sessionsByID`
    // (`lastEventAt` at least), and the collapsed notch must not re-render for that.
    private(set) var wingActivity: WingActivity?
    /// The limit the collapsed notch draws as a ring; nil until one is running out.
    private(set) var ringLimit: AgentLimitWindow?
    var planLimits: [AgentLimits] = [] {
        didSet { if planLimits != oldValue { refreshCollapsedNotch() } }
    }
    /// Off: the collapsed notch never shows a limit. The panel and the banner still do.
    var showsLimitRing = !UserDefaults.standard.bool(forKey: AppModel.limitRingHiddenKey) {
        didSet {
            UserDefaults.standard.set(!showsLimitRing, forKey: Self.limitRingHiddenKey)
            refreshCollapsedNotch()
        }
    }
    var limitAlert: LimitAlert?
    /// `LimitAlert.key`s already shown, so each window warns once per step across launches.
    @ObservationIgnored var announcedLimits = Set(
        UserDefaults.standard.stringArray(forKey: AppModel.announcedLimitsKey) ?? []
    ) {
        didSet {
            UserDefaults.standard.set(Array(announcedLimits), forKey: Self.announcedLimitsKey)
        }
    }
    @ObservationIgnored var limitsReadAt: Date?
    @ObservationIgnored var limitsTask: Task<Void, Never>?
    @ObservationIgnored var limitAlertTask: Task<Void, Never>?
    /// Tokens used per session id, without cached input.
    var sessionTokens: [String: Int] = [:]
    @ObservationIgnored let tokenCounter = SessionTokenCounter()
    private(set) var collapsedSummary = CollapsedNotchView.spokenSummary([], activity: nil)
    var inboxCompletions = InboxCompletions()
    var ciDismissals = CIDismissals(
        shaByPR: UserDefaults.standard.dictionary(forKey: AppModel.ciDismissalsKey)
            as? [String: String] ?? [:]
    ) {
        didSet {
            UserDefaults.standard.set(ciDismissals.shaByPR, forKey: Self.ciDismissalsKey)
            refreshCollapsedNotch()
        }
    }
    /// Failing CI the open Inbox has shown, so the collapsed notch stops announcing it.
    @ObservationIgnored var seenFailingCI = CIDismissals(
        shaByPR: UserDefaults.standard.dictionary(forKey: AppModel.seenFailingCIKey)
            as? [String: String] ?? [:]
    ) {
        didSet {
            guard seenFailingCI != oldValue else { return }
            UserDefaults.standard.set(seenFailingCI.shaByPR, forKey: Self.seenFailingCIKey)
            refreshCollapsedNotch()
        }
    }
    private(set) var activityLog = ToolActivityLog()
    var panelTab: PanelTab = .sessions
    /// Changed only through `setFeature`, which saves it; shot runs set it without saving.
    var features = FeatureVisibility(
        stored: UserDefaults.standard.dictionary(forKey: FeatureVisibility.defaultsKey))
    /// The agent whose detail view is pushed inside the Sessions tab.
    var selectedAgentID: String?
    var hotKeyUses = UserDefaults.standard.integer(forKey: AppModel.hotKeyUsesKey) {
        didSet { UserDefaults.standard.set(hotKeyUses, forKey: Self.hotKeyUsesKey) }
    }
    var alertsEnabled = !UserDefaults.standard.bool(forKey: AppModel.alertsDisabledKey) {
        didSet { UserDefaults.standard.set(!alertsEnabled, forKey: Self.alertsDisabledKey) }
    }
    var gitContexts: [String: GitContext] = [:]
    /// Cwds the git resolver has answered for, a work tree or not, so rows know a branch line
    /// may still arrive.
    var gitResolvedCwds: Set<String> = []
    var outbox = Outbox()
    var prLookups: [String: PRLinkState] = [:]
    var turnChanges: [String: TurnChanges] = [:]
    var turnDiffErrors: [String: String] = [:]
    var readingTurnDiffs: [String: UUID] = [:]
    @ObservationIgnored var turnPrompts: [String: String] = [:]
    var turnCaptures = TurnCaptures()
    var replyDrafts: [String: String] = [:]
    /// Images and files waiting in each session's message field, in the order added.
    var replyAttachments: [String: [ReplyAttachment]] = [:]
    /// Why files were refused, or a reply not sent, shown under each session's message field.
    var replyNotices: [String: String] = [:]
    var agentFileCards = AgentFilesCards()
    /// Off: files agents send are deleted when their session ends or their card is closed,
    /// and leftovers at launch.
    var keepAgentFiles = UserDefaults.standard.bool(forKey: AppModel.keepAgentFilesKey) {
        didSet { UserDefaults.standard.set(keepAgentFiles, forKey: Self.keepAgentFilesKey) }
    }
    @ObservationIgnored let agentFiles = AgentFileStore(root: AgentFileStore.defaultRoot)
    /// One mode for every session, kept while the app runs, as the last one picked.
    var beforeAfterMode: BeforeAfterMode = .split
    @ObservationIgnored var beforeCaptures: [String: Task<Void, Never>] = [:]
    @ObservationIgnored let captureQueue = CaptureQueue()
    @ObservationIgnored let snapshotter = WebSnapshotter()
    @ObservationIgnored let pixelDiff = PixelDiff()
    var endedWorktrees: [EndedWorktree] = []
    var cleanableWorktrees: [String: CleanableWorktree] = [:]
    var freedWorktrees: [String: DiskUsage?] = [:]
    @ObservationIgnored let gitResolver = GitContextResolver(runner: ProcessRunner())
    /// Replaced by the perf replay with one in a scratch folder, which no other copy clears.
    @ObservationIgnored var turnDiffs = TurnDiffTracker()
    @ObservationIgnored var prLookup: PRLookup?
    let cleaner = CleanerModel()
    /// Replaced by the shot run with one answered by made-up simctl output.
    var simulator = SimulatorModel()
    /// Replaced by the shot run with a runner on a scratch folder.
    var chat = ChatRunner(configuration: AppModel.chatConfiguration())
    /// The chat whose thread is pushed inside the Chat tab.
    var selectedChatID: UUID?
    var chatAgent: ChatAgent = .claude
    var chatModel: String?
    var chatMode: ChatMode = .chat
    /// The folder the next Ask or Code chat runs in.
    var chatProject: URL?
    var chatProjects: [ChatProject] = []
    @ObservationIgnored var chatProjectsScannedAt: Date?
    var newChatDraft = ""
    var newChatAttachments: [ChatAttachment] = []
    var chatDrafts: [UUID: String] = [:]
    var chatDraftAttachments: [UUID: [ChatAttachment]] = [:]
    var chatNotice: String?
    /// Why files were refused or a message not sent, shown by the field it is about (`nil` is
    /// the new-chat card): a long thread sits at its bottom, where `chatNotice` is off screen.
    var chatFieldNotices: [UUID?: String] = [:]
    @ObservationIgnored let codexModels = ChatModelCatalog.codex()
    #if DEBUG
    /// A streaming answer for the shot run, which never launches a CLI.
    @ObservationIgnored var stagedChatActivities: [UUID: ChatActivity] = [:]
    #endif
    var agentHooks = AgentHooksModel()
    var codexHooks = AgentHooksModel.codex()
    /// Files gathered from anywhere to move or send together; saved on every change.
    var shelves = ShelfBoard() {
        didSet {
            guard shelves != oldValue else { return }
            shelvesChanged(from: oldValue)
        }
    }
    /// Rows selected on the active shelf.
    var shelfSelection: Set<UUID> = []
    /// The row whose name field is open.
    var shelfRenamingID: UUID?
    /// The chip whose name field is open.
    var shelfRenamingShelfID: UUID?
    var shelfNotice: ShelfNotice? {
        didSet {
            if let shelfNotice, shelfNotice.id != oldValue?.id { shelfJobNotice = nil }
            deleteUnlistedOwnFiles()
        }
    }
    /// The latest news, while `shelfNotice` still offers to put files back on the shelf.
    var shelfJobNotice: ShelfNotice? {
        didSet { deleteUnlistedOwnFiles() }
    }
    /// The app's own files (copied images and text, zips) no shelf lists, kept only while the
    /// notice can undo their removal or an action still needs them.
    @ObservationIgnored var unlistedOwnFiles: [URL] = []
    /// Files being zipped, moved or copied.
    var shelfJob: ShelfJob? {
        didSet { deleteUnlistedOwnFiles() }
    }
    @ObservationIgnored var shelfJobTask: Task<Void, Never>?
    /// The footer's Share button, which the share picker points at.
    @ObservationIgnored weak var shelfShareAnchor: NSView?
    /// The share whose picker is open. Clicks in it land outside the panel and must not close it.
    @ObservationIgnored weak var openSharePicker: ShelfSharing?
    /// Files waiting for a folder to be picked.
    @ObservationIgnored var shelfFilesAwaitingFolder: [URL] = []
    /// Where the file drag over the open panel would land; nil with none over it.
    var shelfDropTarget: ShelfDropTarget?
    /// The notch opened for a file drag from outside: it shows where the files can go.
    var fileDrop: FileDrop?
    /// The file action at work, or how the last one ended.
    var fileActionStatus: FileActionStatus?
    @ObservationIgnored var fileActionTask: Task<Void, Never>?
    /// An action dropped on the notch: the panel shows its status alone until it closes.
    var showsFileActionPage = false
    /// A window is being dragged over the open notch, which shows the snap layouts.
    var snapDrag: SnapDrag?
    /// Each snap part's frame in the panel's content view, origin top-left, for hit-testing a
    /// drag the panel itself never receives.
    @ObservationIgnored var snapSlotFrames: [SnapSlot: CGRect] = [:]
    /// Replaced by the shot run with one in a scratch folder, so it never writes the real shelf.
    @ObservationIgnored var shelfStore = ShelfStore()
    var shelfLifetime = UserDefaults.standard.string(forKey: ShelfLifetime.defaultsKey)
        .flatMap(ShelfLifetime.init(rawValue:)) ?? .day {
        didSet {
            UserDefaults.standard.set(shelfLifetime.rawValue, forKey: ShelfLifetime.defaultsKey)
            restartExpiredShelves()
        }
    }
    /// Off: a shelf the user emptied or never used stays until they delete it.
    var removesEmptyShelves = !UserDefaults.standard.bool(forKey: AppModel.keepEmptyShelvesKey) {
        didSet {
            UserDefaults.standard.set(!removesEmptyShelves, forKey: Self.keepEmptyShelvesKey)
            restartExpiredShelves()
        }
    }
    #if DEBUG
    /// Sizes and kinds for the shot run's made-up files, which are not on disk.
    @ObservationIgnored var stagedShelfFacts: [UUID: ShelfFileFacts] = [:]
    #endif

    @ObservationIgnored var onNewBanner: (() -> Void)?
    @ObservationIgnored var onBannerCleared: (() -> Void)?
    @ObservationIgnored var isPanelExpanded: () -> Bool = { false }
    @ObservationIgnored var completionExpiryTask: Task<Void, Never>?
    var simulatorOffer: SimulatorShutdownOffer?
    @ObservationIgnored var simulatorOfferTask: Task<Void, Never>?
    var welcome: Welcome?
    @ObservationIgnored var welcomeTask: Task<Void, Never>?
    @ObservationIgnored var appVersion = AppVersion.current
    var update = AppUpdate.idle
    var isOfferingUpdate = false
    @ObservationIgnored var updateOfferTask: Task<Void, Never>?
    /// nil for a copy that must not update itself, such as one outside Applications.
    var updater: AppUpdater?
    @ObservationIgnored var simulatorAppObservers: [NSObjectProtocol] = []
    @ObservationIgnored var onFocused: (() -> Void)?
    @ObservationIgnored var onOpenSettings: ((SettingsTab) -> Void)?
    @ObservationIgnored let messenger = SessionMessenger()
    @ObservationIgnored var outboxTask: Task<Void, Never>?
    @ObservationIgnored var onPinForTyping: (() -> Void)?
    /// Starts or stops watching for window drags; the app delegate owns the watcher.
    @ObservationIgnored var onSnapZonesChanged: ((Bool) -> Void)?
    /// Makes a notch that is still pinned key again after a file picker, without re-opening one
    /// the user collapsed meanwhile; gives activation back to `appBeforeActivation` if it closed.
    @ObservationIgnored var onPickerClosed: (() -> Void)?
    /// The app in front before the file picker or Quick Look activated ShibaNotch, re-activated
    /// on collapse.
    @ObservationIgnored var appBeforeActivation: NSRunningApplication?
    /// Bumped when the field should take typing again, such as after the picker closes.
    var chatFieldFocusRequest = 0
    /// The chat or reply field that appears next takes typing. `chatFieldFocusRequest` only
    /// reaches a field already on screen.
    @ObservationIgnored var focusesNextField = false
    /// Imports still running per draft (`nil` is the new-chat card): picked, pasted or dropped
    /// files being copied in. Send waits for them so a message never leaves without one.
    var chatImports: [UUID?: Int] = [:]
    /// The banner asks for key status while a deny note or typed answer is being written.
    @ObservationIgnored var onBannerTyping: ((Bool) -> Void)?
    @ObservationIgnored let attachmentStore = ReplyAttachmentStore()

    @ObservationIgnored private var broker: ApprovalBroker?
    @ObservationIgnored private var server: HookServer?
    @ObservationIgnored private var serverApprovalWindow: Int?
    @ObservationIgnored private var approvalTask: Task<Void, Never>?
    @ObservationIgnored private var prTask: Task<Void, Never>?
    @ObservationIgnored private var pruneTask: Task<Void, Never>?
    /// When sessions sent SessionEnd, until their file in `~/.claude/sessions` is gone.
    @ObservationIgnored private var sessionEnds: [String: Date] = [:]
    @ObservationIgnored private var gitCatchUpTask: Task<Void, Never>?
    private let liveSessions = LiveSessionReader()

    private static let pruneInterval: Duration = .seconds(60)
    /// While a session is busy: Esc in Claude sends no hook, so only its file says it is idle.
    private static let busyScanInterval: Duration = .seconds(3)
    private static let maxIdle: TimeInterval = 30 * 60
    /// How long files of a reply are kept when its session never said it ended.
    static let attachmentLifetime: TimeInterval = 7 * 24 * 60 * 60
    private static let minimumPRRefreshSeconds = 30
    static let alertsDisabledKey = "completionAlertsDisabled"
    static let hotKeyUsesKey = "hotKeyUses"
    static let keepEmptyShelvesKey = "keepEmptyShelves"
    static let keepAgentFilesKey = "keepAgentFiles"
    static let ciDismissalsKey = "ciDismissals"
    static let seenFailingCIKey = "seenFailingCI"
    static let limitRingHiddenKey = "limitRingHidden"
    static let announcedLimitsKey = "announcedPlanLimits"
    private static let tmuxCandidates = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux"]
    nonisolated private static let log = Logger(subsystem: "dev.shiba.notch", category: "focus")

    /// Left out: sessions idle for so long that they should not light the notch or poll for news.
    var activeSessions: [AgentSession] { sessions.filter { !$0.isQuiet } }

    /// In `AgentSession.displayOrder`; the Sessions tab holds it still under the pointer.
    var sessions: [AgentSession] {
        // A question's only hook event is a PreToolUse, which reads as working.
        let asking = Set(approvals.filter { $0.question != nil }.map(\.sessionId))
        return sessionsByID.values
            .filter { $0.phase != .ended }
            .map { session in
                guard asking.contains(session.id) else { return session }
                var waiting = session
                waiting.phase = .needsInput
                return waiting
            }
            .sorted(by: AgentSession.displayOrder)
    }

    /// Assigns only on a real change, so views reading these are not invalidated per event.
    private func refreshCollapsedNotch() {
        let current = activeSessions
        let fullest = showsLimitRing
            ? PlanLimits.ringWindow(in: planLimits, running: Set(current.map(\.agent))) : nil
        let limit = fullest.flatMap { $0.window.level == .normal ? nil : $0 }
        let activity = WingActivity.current(
            for: current, finishedCount: completions.entries.count,
            failingCICount: InboxFeed.failingCI(
                in: prs, hiddenBy: ciDismissals, seenFailingCI).count,
            limitPercent: limit?.window.percent)
        let summary = CollapsedNotchView.spokenSummary(
            current, activity: activity, limit: limit)
        if limit != ringLimit { ringLimit = limit }
        if activity != wingActivity { wingActivity = activity }
        if summary != collapsedSummary { collapsedSummary = summary }
    }

    var banner: NotchBanner? {
        NotchBanner.current(
            approvals: approvals, completions: completions, alertsEnabled: alertsEnabled,
            limitAlert: limitAlert, simulatorOffer: simulatorOffer, welcome: welcome,
            update: update.showsBanner(isOffering: isOfferingUpdate) ? update : nil)
    }

    /// Throws when the hook server cannot bind its socket (usually another instance is running).
    func start() throws {
        loadConfig()
        loadShelves()
        clearExpiredShelves()
        if !keepAgentFiles { agentFiles.removeAll() }
        let broker = ApprovalBroker()
        let server = HookServer(
            socketURL: NotchPaths.socketURL,
            broker: broker,
            approvalWindow: .seconds(config.approvalWindowSeconds),
            windowOverride: { [weak self] sessionID in
                await self?.approvalWindow(forSession: sessionID)
            },
            onEvent: { [weak self] event in await self?.handle(event) },
            snapshot: { [weak self] in await self?.snapshot() ?? Data() },
            agentRoutes: makeAgentRoutes(),
            simulatorRoute: makeSimulatorRoute()
        )
        try server.start()
        turnDiffs.removeLeftovers()
        turnCaptures.removeLeftovers()
        let store = attachmentStore
        let cutoff = Date().addingTimeInterval(-Self.attachmentLifetime)
        Task.detached(priority: .utility) { store.removeStale(olderThan: cutoff) }
        self.broker = broker
        self.server = server
        serverApprovalWindow = config.approvalWindowSeconds
        subscribe(to: broker)
        connectCleaner()
        startPRPolling()
        startPruning()
        startLimitsPolling()
        watchSimulatorApp()
    }

    func shutdown() async {
        shelfNotice = nil
        shelfJobNotice = nil
        approvalTask?.cancel()
        prTask?.cancel()
        pruneTask?.cancel()
        gitCatchUpTask?.cancel()
        limitsTask?.cancel()
        limitAlertTask?.cancel()
        completionExpiryTask?.cancel()
        outboxTask?.cancel()
        shelfJobTask?.cancel()
        await broker?.cancelAll()
        server?.stop()
        await chat.stopAll()
        await simulator.finishRecording()
        // Last, as a large move takes a while: the shelf must learn where its files went.
        await shelfJobTask?.value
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
        if let owner = chat.codeChat(owning: sessionID), features.isOn(.chat) {
            openChat(owner.id)
            return
        }
        guard let session = sessionsByID[sessionID] else { return }
        focus(target: session.focus, agent: session.agent)
    }

    /// "Ghostty" for "Open in Ghostty"; nil once the session is gone.
    func focusAppName(sessionID: String) -> String? {
        if chat.codeChat(owning: sessionID) != nil { return "Chat" }
        guard let session = sessionsByID[sessionID] else { return nil }
        return SessionFocuser.appName(
            for: session.focus, agent: session.agent, installedApp: Self.installedApp)
    }

    private static func installedApp(bundleID: String) -> FocusApp? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map {
            FocusApp(name: $0.deletingPathExtension().lastPathComponent, bundleID: bundleID)
        }
    }

    func focus(target: FocusTarget, agent: ChatAgent = .claude) {
        let action = SessionFocuser.action(
            for: target, agent: agent, installedApp: Self.installedApp)
        switch action {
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

    /// Nil for a Code chat: its socket closes when the message's CLI exits; its thread's
    /// own field is the way to reply.
    func messagingSocket(for sessionID: String) -> String? {
        guard chat.codeChat(owning: sessionID) == nil else { return nil }
        return sessionsByID[sessionID]?.focus.messagingSocket
    }

    func openSettings(tab: SettingsTab = .general) {
        onOpenSettings?(tab)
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

    /// A Code chat's question has no other place to be answered, so it always waits.
    private func dropAnsweredQuestions(sessionID: String) {
        guard chat.codeChat(owning: sessionID) == nil else { return }
        for approval in approvals where approval.sessionId == sessionID && approval.question != nil {
            decide(id: approval.id, decision: .passthrough)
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
        hotKeyError = "\(HotKey.spokenName) is unavailable (\(error)). Hover the notch instead."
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

    private func handle(_ event: HookEvent) async {
        let now = Date()
        let before = sessionsByID[event.sessionId]
        SessionReducer.apply(event, to: &sessionsByID, now: now)
        activityLog.apply(event, now: now)
        if event.hookEventName == "SessionEnd" {
            sessionEnds[event.sessionId] = now
        } else {
            sessionEnds[event.sessionId] = nil
        }
        if event.settlesOpenQuestion { dropAnsweredQuestions(sessionID: event.sessionId) }
        if event.hookEventName == "SessionEnd", selectedAgentID == event.sessionId {
            selectedAgentID = nil
        }
        // A Code chat's CLI ends after every message, and the user reads its answer in the
        // Chat tab: no worktree cleanup offer, finished banner or reply outbox per message.
        if chat.codeChat(owning: event.sessionId) == nil {
            noteEndedWorktree(for: event, now: now)
            noteCompletion(for: event, before: before, now: now)
            noteOutbox(for: event)
        }
        Task { await refreshGitContext(for: event) }
        trackCaptures(for: event, now: now)
        if event.hookEventName == "SessionEnd" { replyDrafts[event.sessionId] = nil }
        Task { await refreshTitle(for: event) }
        Task { await refreshTokens(for: event) }
        await trackTurnDiff(for: event)
        await holdForBefore(of: event, arrivedAt: now)
    }

    private static let titleRefreshEvents: Set = ["SessionStart", "UserPromptSubmit", "Stop"]

    /// Re-reads the transcript's title when it can have changed: the desktop app writes one
    /// shortly after the first prompt and again on a rename, so a turn boundary picks it up.
    private func refreshTitle(for event: HookEvent) async {
        guard let session = sessionsByID[event.sessionId],
              let path = session.transcriptPath
        else { return }
        let turnBoundary = Self.titleRefreshEvents.contains(event.hookEventName)
        guard turnBoundary || session.title == nil else { return }
        let found = await Task.detached { SessionTitle.read(transcriptAt: path) }.value
        guard let current = sessionsByID[event.sessionId] else { return }
        let next = SessionTitle.merged(current: current.title, found: found)
        if next != current.title { sessionsByID[event.sessionId]?.title = next }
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
        // By arrival, not deadline: a Code chat's longer window must not put a newer approval
        // ahead of the one the user is reading.
        approvals = list.sorted {
            ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString)
        }
        if hasNew {
            completions.approvalArrived()
            onNewBanner?()
        } else if list.isEmpty, !wasEmpty {
            onBannerCleared?()
        }
    }

    func refreshPullRequests() {
        prsRefreshing = true
        startPRPolling()
    }

    private func startPRPolling() {
        prTask?.cancel()
        guard let ghPath = PRService.locateGH() else {
            prError = "gh not found, install with brew install gh"
            prs = []
            prsLoaded = true
            prsRefreshing = false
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
                await self?.refreshCleanableWorktrees()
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
            let fetched = PRService.keepingKnownStatus(
                in: try await service.fetch(watchedRepos: repos), from: prs)
            guard !Task.isCancelled else { return }
            prs = fetched
            ciDismissals.prune(keeping: fetched)
            seenFailingCI.prune(keeping: fetched)
            prsLoaded = true
            prsRefreshing = false
            prError = nil
        } catch {
            guard !Task.isCancelled else { return }
            if case let .partial(pullRequests, _)? = error as? PRServiceError {
                prs = PRService.keepingKnownStatus(in: pullRequests, from: prs)
            }
            prsLoaded = true
            prsRefreshing = false
            prError = "Could not load pull requests: \(error.localizedDescription)\n"
                + "Check that gh auth status passes in Terminal. "
                + "ShibaNotch tries again in \(config.prRefreshSeconds) s."
        }
    }

    private func startPruning() {
        pruneTask = Task { [weak self] in
            var lastPrune: ContinuousClock.Instant?
            while !Task.isCancelled {
                if lastPrune.map({ $0.duration(to: .now) >= Self.pruneInterval }) ?? true {
                    lastPrune = .now
                    await self?.prune()
                } else if self?.sessionsByID.values.contains(where: { $0.phase != .idle })
                    == true
                {
                    await self?.refreshLiveSessions()
                }
                do {
                    try await Task.sleep(for: Self.busyScanInterval)
                } catch {
                    return
                }
            }
        }
    }

    private func prune() async {
        await refreshLiveSessions()
        guard !Task.isCancelled else { return }
        clearExpiredShelves()
        // A reply may have held on to some until its session ended.
        deleteUnlistedOwnFiles()
        pruneGitContexts()
        pruneTokens(keeping: Array(sessionsByID.values))
        catchUpGitContexts()
    }

    /// Apart from the scan loop: git and gh can take seconds per folder.
    private func catchUpGitContexts() {
        guard gitCatchUpTask == nil else { return }
        gitCatchUpTask = Task { [weak self] in
            defer { self?.gitCatchUpTask = nil }
            guard let self else { return }
            let known = gitResolvedCwds
            for cwd in Set(sessionsByID.values.map(\.cwd)).subtracting(known) {
                guard !Task.isCancelled else { return }
                await refreshGitContext(cwd: cwd, trigger: .other)
            }
        }
    }

    private func refreshLiveSessions() async {
        let reader = liveSessions
        let scan = await Task.detached(priority: .utility) { reader.scan() }.value
        guard !Task.isCancelled else { return }
        var sessions = sessionsByID
        SessionReducer.reconcile(
            &sessions, with: scan, ended: sessionEnds, now: Date(), maxIdle: Self.maxIdle)
        sessionEnds = sessionEnds.filter { scan.running[$0.key] != nil }
        guard sessions != sessionsByID else { return }
        let before = Set(sessionsByID.keys)
        sessionsByID = sessions
        activityLog.retain(sessionIDs: Set(sessionsByID.keys))
        let dropped = before.subtracting(sessionsByID.keys)
        forgetTurnDiffs(sessionIds: dropped)
        forgetCaptures(sessionIds: dropped)
        for id in dropped {
            replyDrafts[id] = nil
            replyAttachments[id] = nil
            replyNotices[id] = nil
        }
    }
}

#if DEBUG
/// Made-up state for `scripts/readme-shots.sh`. It lives in this file because the setters it
/// fills are private.
struct StagedState {
    var events: [(event: HookEvent, at: Date)] = []
    var approvals: [PendingApproval] = []
    var prs: [PullRequest] = []
    var completions: [Completion] = []
    var inboxCompletions: [Completion] = []
    var gitContexts: [String: GitContext] = [:]
    var prLookups: [String: PRLinkState] = [:]
}

extension AppModel {
    /// Folds events through the same reducers as `handle(_:)`, minus git, turn diffs and alerts.
    func stage(_ state: StagedState, now: Date) {
        for (event, at) in state.events {
            SessionReducer.apply(event, to: &sessionsByID, now: at)
            activityLog.apply(event, now: at)
        }
        approvals = state.approvals
        prs = state.prs
        prsLoaded = true
        for completion in state.completions {
            _ = completions.add(
                completion, now: now, approvalPending: false, panelExpanded: false)
        }
        for completion in state.inboxCompletions { inboxCompletions.add(completion) }
        gitContexts = state.gitContexts
        gitResolvedCwds = Set(state.events.map(\.event.cwd))
        prLookups = state.prLookups
    }

    /// Feeds hook events through `handle(_:)` without the pull request polling, which would
    /// call gh, or the installed copy's socket.
    func startReplayServer(at socketURL: URL) throws -> HookServer {
        let server = HookServer(
            socketURL: socketURL, broker: ApprovalBroker(), approvalWindow: .seconds(1),
            onEvent: { [weak self] event in await self?.handle(event) },
            snapshot: { [weak self] in await self?.snapshot() ?? Data() })
        try server.start()
        return server
    }
}
#endif

private struct Snapshot: Encodable {
    let sessions: [AgentSession]
    let approvals: [PendingApproval]
    let prs: [PullRequest]
}
