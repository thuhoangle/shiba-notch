import Foundation
import NotchCore
import Observation
import os

/// What the confirmation card is asking about. Detached removal has two steps: the commit list,
/// then the final confirm (with the typed name when any commit exists only there).
enum CleanerConfirmation: Equatable {
    /// With the gitignored files removal deletes, as read when the user asked.
    case removeWorktree(WorktreeRow, ignored: [String])
    case detachedCommits(DetachedReview)
    case detachedFinal(DetachedReview)
    case dropNodeModules(WorktreeRow)
    case cleanCache(CacheEntry)
    case cleanAllSafe(SafeBatch)
}

/// Every safe worktree and safe cache at the moment the user asked, for one confirmation.
struct SafeBatch: Equatable {
    let rows: [WorktreeRow]
    let ignored: [String: [String]]
    let caches: [CacheEntry]
}

/// What a batch could not do; the rest of the batch still ran.
struct BatchFailures: LocalizedError {
    let messages: [String]

    var errorDescription: String? {
        "\(messages.count) skipped: " + messages.joined(separator: "; ")
    }
}

enum CleanerSelection: Hashable {
    case worktree(String)
    case cache(String)
}

/// Measured size per path; a key with a nil value means du ran and could not size it.
typealias UsageMap = [String: DiskUsage?]

@MainActor
@Observable
final class CleanerModel {
    var selection: CleanerSelection?
    private(set) var repos: [RepoScan] = []
    private(set) var usage: UsageMap = [:]
    private(set) var cacheUsage: UsageMap = [:]
    private(set) var isScanning = false
    private(set) var hasScanned = false
    private(set) var confirmation: CleanerConfirmation?
    private(set) var isWorking = false
    private(set) var actionError: String?
    /// True after a scan found no repos.conf, so the worktree list is empty by design.
    private(set) var hasNoReposConf = false
    let caches: [CacheEntry]

    @ObservationIgnored var sessionPaths: () -> [String] = { [] }
    @ObservationIgnored var prLookup: () -> PRLookup? = { nil }
    /// Keeps the panel open and able to take typing while a confirmation is up.
    @ObservationIgnored var onPin: (() -> Void)?
    @ObservationIgnored var onWorktreeRemoved: ((String, DiskUsage?) -> Void)?

    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var cacheTask: Task<Void, Never>?
    // A cancelled scan can still deliver one buffered update; it must not land in the new one.
    @ObservationIgnored private var generation = 0
    /// Path to tile position; read only alongside `isScanning`, which changes with it.
    @ObservationIgnored private var settledRank: [String: Int] = [:]
    @ObservationIgnored private let home: String
    // du on a 7 G worktree and brew/pnpm cleanups outlast the 30 s default.
    @ObservationIgnored private let runner = ProcessRunner(
        timeout: .seconds(900), qualityOfService: .utility)
    @ObservationIgnored private let fileSystem = LocalFileSystem()
    nonisolated private static let log = Logger(subsystem: "dev.shiba.notch", category: "cleaner")

    init(home: String = FileManager.default.homeDirectoryForCurrentUser.path) {
        self.home = home
        caches = CacheCatalog.entries(home: home)
    }

    private var scanner: WorktreeScanner {
        WorktreeScanner(runner: runner, fileSystem: fileSystem, prLookup: prLookup())
    }

    private var cleaner: Cleaner {
        Cleaner(runner: runner, fileSystem: fileSystem, scanner: scanner, home: home)
    }

    /// Scans run only here: on the first open of the tab and on Rescan.
    func tabOpened() {
        if !hasScanned { rescan() }
    }

    func rescan() {
        scanTask?.cancel()
        cacheTask?.cancel()
        hasScanned = true
        isScanning = true
        actionError = nil
        repos = []
        selection = nil
        usage = [:]
        cacheUsage = [:]
        generation += 1
        let current = generation
        let stream = scanner.scan(repos: loadRepos())
        scanTask = Task { [weak self] in
            for await update in stream where self?.generation == current {
                self?.apply(update)
            }
        }
        cacheTask = Task(priority: .utility) { [weak self, runner, caches] in
            for entry in caches {
                guard let path = entry.path, !Task.isCancelled else { continue }
                let measured = await DiskUsageProbe.measure(path, runner: runner)
                guard self?.generation == current else { return }
                self?.cacheUsage[entry.id] = measured
            }
        }
    }

    var selectedRow: WorktreeRow? {
        guard case let .worktree(path) = selection else { return nil }
        return allRows.first { $0.path == path }
    }

    var selectedCache: CacheEntry? {
        guard case let .cache(id) = selection else { return nil }
        return caches.first { $0.id == id }
    }

    /// The order the last finished scan settled on; rows it has not placed follow in scan order,
    /// so tiles keep their places through a rescan.
    func ordered(_ rows: [WorktreeRow]) -> [WorktreeRow] {
        rows.enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map(\.element)
    }

    private func rank(_ row: WorktreeRow) -> Int {
        settledRank[row.path] ?? .max
    }

    /// Known rows keep their rank; rows new to this scan follow, biggest first.
    private func settleOrder() {
        let known = ordered(allRows).filter { settledRank[$0.path] != nil }
        let new = allRows.filter { settledRank[$0.path] == nil }
            .sorted { kilobytes($0) > kilobytes($1) }
        settledRank = Dictionary(
            (known + new).enumerated().map { ($1.path, $0) }, uniquingKeysWith: min)
    }

    func kilobytes(_ row: WorktreeRow) -> Int64 {
        (usage[row.path] ?? nil)?.kilobytes ?? 0
    }

    func toggleSelection(_ item: CleanerSelection) {
        selection = selection == item ? nil : item
    }

    var safeRows: [WorktreeRow] {
        allRows.filter { verdict(for: $0).isSafe }.sorted { kilobytes($0) > kilobytes($1) }
    }

    /// Safe caches that have something to run; report-only entries are never in a batch.
    var safeCaches: [CacheEntry] {
        caches.filter { $0.safety == .safe && $0.action != .reportOnly }
    }

    /// What Clean all is sure to free: safe worktrees plus the safe caches it trashes whole. A
    /// tool-owned store is left out: its tool keeps what projects still use, so its size is only
    /// an upper bound.
    var safeKilobytes: Int64 {
        let worktrees = safeRows.map(kilobytes).reduce(0, +)
        let cached = safeCaches.filter { $0.action == .trashContents }
            .compactMap { cacheUsage[$0.id] ?? nil }.map(\.kilobytes)
        return worktrees + cached.reduce(0, +)
    }

    private var allRows: [WorktreeRow] {
        repos.flatMap { scan -> [WorktreeRow] in
            if case let .scanned(rows) = scan.status { return rows }
            return []
        }
    }

    func isInUse(_ row: WorktreeRow) -> Bool {
        WorktreeUsage.isInUse(row.path, sessionPaths: sessionPaths(), fileSystem: fileSystem)
    }

    func verdict(for row: WorktreeRow) -> WorktreeVerdict {
        WorktreeSafety.verdict(for: row, inUse: isInUse(row))
    }

    func ask(_ request: CleanerConfirmation) {
        actionError = nil
        confirmation = request
        onPin?()
    }

    /// The card names the gitignored files git will delete, so they are read before it opens.
    func askRemove(_ row: WorktreeRow) {
        perform { cleaner in
            let ignored = try await cleaner.ignoredFiles(row.path)
            self.ask(.removeWorktree(row, ignored: ignored))
        }
    }

    func askCleanAllSafe() {
        let rows = safeRows
        let batchCaches = safeCaches
        perform { cleaner in
            var ignored: [String: [String]] = [:]
            for row in rows {
                ignored[row.path] = try await cleaner.ignoredFiles(row.path)
            }
            self.ask(.cleanAllSafe(SafeBatch(rows: rows, ignored: ignored, caches: batchCaches)))
        }
    }

    /// For a worktree asked about outside the Cleaner tab, which may not have scanned: the card
    /// and the freed size both need its size.
    func askRemoveMeasured(_ row: WorktreeRow) {
        perform { cleaner in
            async let ignored = cleaner.ignoredFiles(row.path)
            self.usage[row.path] = await DiskUsageProbe.measure(row.path, runner: self.runner)
            self.ask(.removeWorktree(row, ignored: try await ignored))
        }
    }

    /// The row for a linked worktree of a repo in repos.conf; nil when none lists it.
    func worktreeRow(at path: String) async -> WorktreeRow? {
        let scanner = scanner
        let repos: [RepoEntry]
        do {
            repos = try readRepos() ?? []
        } catch {
            Self.log.error("No repos.conf for \(path, privacy: .public): \(error, privacy: .public)")
            return nil
        }
        for repo in repos {
            do {
                if let row = try await scanner.inspect(repo: repo, path: path) { return row }
            } catch {
                let reason = error.localizedDescription
                Self.log.error(
                    "Inspecting \(repo.path, privacy: .public): \(reason, privacy: .public)")
            }
        }
        return nil
    }

    /// Step one of a detached removal reads the commits before anything is shown.
    func askRemoveDetached(_ row: WorktreeRow) {
        perform { cleaner in
            let review = try await cleaner.reviewDetached(row)
            self.ask(.detachedCommits(review))
        }
    }

    /// A running action cannot be called back once git or the tool has started, so the card
    /// stays until it finishes rather than pretending to stop it.
    func cancel() {
        guard !isWorking else { return }
        confirmation = nil
    }

    func confirm(typedName: String) {
        guard let request = confirmation else { return }
        if case let .detachedCommits(review) = request {
            confirmation = .detachedFinal(review)
            return
        }
        let paths = sessionPaths()
        perform { cleaner in
            try await self.run(request, cleaner: cleaner, typedName: typedName, paths: paths)
            self.confirmation = nil
        }
    }

    private func run(
        _ request: CleanerConfirmation, cleaner: Cleaner, typedName: String, paths: [String]
    ) async throws {
        switch request {
        case let .removeWorktree(row, ignored):
            try await cleaner.removeWorktree(row, sessionPaths: paths, shownIgnored: ignored)
            drop(row)
        case let .detachedFinal(review):
            try await cleaner.removeDetached(review, typedName: typedName, sessionPaths: paths)
            drop(review.row)
        case let .dropNodeModules(row):
            try cleaner.dropNodeModules(row, sessionPaths: paths)
            usage[row.path] = await DiskUsageProbe.measure(row.path, runner: runner)
        case let .cleanCache(entry):
            try await clean(entry, cleaner: cleaner)
        case let .cleanAllSafe(batch):
            try await runBatch(batch, cleaner: cleaner, paths: paths)
        case .detachedCommits:
            break
        }
    }

    private func clean(_ entry: CacheEntry, cleaner: Cleaner) async throws {
        try await cleaner.clean(entry)
        if let path = entry.path {
            cacheUsage[entry.id] = await DiskUsageProbe.measure(path, runner: runner)
        }
    }

    /// One item failing (a commit landed, a tool is missing) skips that item only.
    private func runBatch(_ batch: SafeBatch, cleaner: Cleaner, paths: [String]) async throws {
        var failures: [String] = []
        for row in batch.rows {
            do {
                try await cleaner.removeWorktree(
                    row, sessionPaths: paths, shownIgnored: batch.ignored[row.path] ?? [])
                drop(row)
            } catch {
                failures.append(error.localizedDescription)
            }
        }
        for entry in batch.caches {
            do {
                try await clean(entry, cleaner: cleaner)
            } catch {
                failures.append(error.localizedDescription)
            }
        }
        // The card listed the batch as it was; after a run it is stale, whatever failed.
        confirmation = nil
        if !failures.isEmpty { throw BatchFailures(messages: failures) }
    }

    private func perform(_ work: @escaping (Cleaner) async throws -> Void) {
        guard !isWorking else { return }
        isWorking = true
        actionError = nil
        let cleaner = cleaner
        Task {
            do {
                try await work(cleaner)
            } catch {
                actionError = "\(error.localizedDescription)\nTry again; if it fails again, rescan in Cleaner."
            }
            isWorking = false
        }
    }

    #if DEBUG
    /// README shot: made-up cache sizes, without running du or reading repos.conf.
    func stageShot(cacheKilobytes: [String: Int64]) {
        hasScanned = true
        cacheUsage = cacheKilobytes.mapValues { Optional(DiskUsage(kilobytes: $0)) }
    }
    #endif

    private func apply(_ update: ScanUpdate) {
        switch update {
        case let .repo(scan): repos.append(scan)
        case let .usage(path, measured): usage[path] = measured
        case .finished:
            settleOrder()
            isScanning = false
        }
    }

    private func drop(_ row: WorktreeRow) {
        onWorktreeRemoved?(row.path, usage[row.path] ?? nil)
        repos = repos.map { scan in
            guard scan.repo == row.repo, case let .scanned(rows) = scan.status else { return scan }
            return RepoScan(repo: scan.repo, status: .scanned(rows.filter { $0.id != row.id }))
        }
        usage[row.path] = nil
        if selection == .worktree(row.path) { selection = nil }
    }

    private func readRepos() throws -> [RepoEntry]? {
        try ReposConf.load(from: ReposConf.defaultURL, home: home)
    }

    private func loadRepos() -> [RepoEntry] {
        do {
            let repos = try readRepos()
            hasNoReposConf = repos == nil
            return repos ?? []
        } catch {
            hasNoReposConf = false
            actionError = "Could not read \(ReposConf.defaultURL.path): "
                + error.localizedDescription
            return []
        }
    }
}
