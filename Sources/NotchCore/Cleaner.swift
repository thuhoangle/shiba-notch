import Foundation

public enum CleanerError: LocalizedError, Equatable {
    case notSafe(path: String, [KeepReason])
    case worktreeGone(String)
    case notDetached(String)
    case reviewOutdated(String)
    case ignoredFilesChanged(String)
    case nameMismatch(expected: String)
    case protectedPath(path: String, reason: String)
    case forbiddenArgument(String)
    case toolMissing(String)
    case reportOnly(String)
    case refused(command: String, message: String)

    public var errorDescription: String? {
        switch self {
        case let .notSafe(path, reasons):
            let list = reasons.map(\.label).joined(separator: ", ")
            return "Kept \((path as NSString).lastPathComponent): \(list)"
        case let .worktreeGone(path): return "git no longer lists \(path); rescan"
        case let .notDetached(path):
            return "\((path as NSString).lastPathComponent) is on a branch now; rescan"
        case let .reviewOutdated(path):
            return "Commits in \((path as NSString).lastPathComponent) changed since the review; "
                + "review again"
        case let .ignoredFilesChanged(path):
            return "Gitignored files in \((path as NSString).lastPathComponent) changed since "
                + "the review; review again"
        case let .nameMismatch(expected): return "Type \(expected) exactly to remove it"
        case let .protectedPath(path, reason): return "Never touched: \(path) (\(reason))"
        case let .forbiddenArgument(argument): return "Refused to run with \(argument)"
        case let .toolMissing(tool): return "\(tool) not found"
        case let .reportOnly(title): return "\(title) is report only"
        case let .refused(command, message):
            return message.isEmpty ? "\(command) failed" : "\(command): \(message)"
        }
    }
}

/// Step one of removing a detached worktree: the commits only its HEAD reaches.
public struct DetachedReview: Sendable, Equatable {
    public let row: WorktreeRow
    /// `git log --oneline` lines.
    public let orphanCommits: [String]
    /// Gitignored paths removal deletes for good, from `IgnoredFiles`.
    public let ignoredFiles: [String]

    public var needsTypedName: Bool { !orphanCommits.isEmpty }
}

public enum CommandPolicy {
    /// Every command the Cleaner runs passes here: no forced removal and no simulator erase,
    /// whatever a caller builds.
    public static func check(_ arguments: [String]) throws {
        for argument in arguments {
            let lowered = argument.lowercased()
            if lowered == "-f" || lowered == "--force" || lowered.hasPrefix("--force=")
                || lowered == "erase"
            {
                throw CleanerError.forbiddenArgument(argument)
            }
        }
    }
}

/// Every destructive action re-reads the state it depends on first, because the scan it was
/// offered from may be minutes old.
public struct Cleaner: Sendable {
    private let runner: any CommandRunner
    private let fileSystem: any FileSystem
    private let scanner: WorktreeScanner
    private let home: String
    private let git: GitCommand

    public init(
        runner: any CommandRunner, fileSystem: any FileSystem, scanner: WorktreeScanner,
        home: String, gitPath: String = "/usr/bin/git"
    ) {
        self.runner = runner
        self.fileSystem = fileSystem
        self.scanner = scanner
        self.home = home
        git = GitCommand(runner: runner, gitPath: gitPath)
    }

    /// Permanent: `git worktree remove` without `--force`, so git itself refuses a dirty tree.
    /// Git does delete gitignored files, so the ones the user was shown must still be all of
    /// them.
    public func removeWorktree(
        _ row: WorktreeRow, sessionPaths: [String], shownIgnored: [String] = []
    ) async throws {
        let fresh = try await reinspect(row)
        let inUse = WorktreeUsage.isInUse(
            fresh.path, sessionPaths: sessionPaths, fileSystem: fileSystem)
        if case let .kept(reasons) = WorktreeSafety.verdict(for: fresh, inUse: inUse) {
            throw CleanerError.notSafe(path: fresh.path, reasons)
        }
        guard try await ignoredFiles(fresh.path) == shownIgnored else {
            throw CleanerError.ignoredFilesChanged(fresh.path)
        }
        try await removeWithGit(fresh)
    }

    public func ignoredFiles(_ path: String) async throws -> [String] {
        let data = try await runGit(in: path, IgnoredFiles.arguments)
        return IgnoredFiles.parse(String(decoding: data, as: UTF8.self))
    }

    public func reviewDetached(_ row: WorktreeRow) async throws -> DetachedReview {
        let fresh = try await reinspect(row)
        guard fresh.entry.branch == nil else { throw CleanerError.notDetached(fresh.path) }
        return DetachedReview(
            row: fresh, orphanCommits: try await orphanCommits(fresh.path),
            ignoredFiles: try await ignoredFiles(fresh.path))
    }

    /// Step two. The commit list is read again and must match what the user reviewed; with any
    /// commit only this HEAD reaches, `typedName` must be the worktree's folder name.
    public func removeDetached(
        _ review: DetachedReview, typedName: String?, sessionPaths: [String]
    ) async throws {
        let fresh = try await reinspect(review.row)
        guard fresh.entry.branch == nil else { throw CleanerError.notDetached(fresh.path) }
        var blockers: [KeepReason] = []
        if fresh.dirtyFiles == nil { blockers.append(.statusUnknown) }
        if let files = fresh.dirtyFiles, files > 0 { blockers.append(.dirty(files)) }
        if fresh.entry.isLocked { blockers.append(.locked) }
        if WorktreeUsage.isInUse(fresh.path, sessionPaths: sessionPaths, fileSystem: fileSystem) {
            blockers.append(.sessionActive)
        }
        guard blockers.isEmpty else { throw CleanerError.notSafe(path: fresh.path, blockers) }
        let orphans = try await orphanCommits(fresh.path)
        guard orphans == review.orphanCommits else {
            throw CleanerError.reviewOutdated(fresh.path)
        }
        if !orphans.isEmpty, typedName != fresh.name {
            throw CleanerError.nameMismatch(expected: fresh.name)
        }
        guard try await ignoredFiles(fresh.path) == review.ignoredFiles else {
            throw CleanerError.ignoredFilesChanged(fresh.path)
        }
        try await removeWithGit(fresh)
    }

    /// Trash, not delete: `pnpm install` brings it back and the Trash can undo it.
    public func dropNodeModules(_ row: WorktreeRow, sessionPaths: [String]) throws {
        if WorktreeUsage.isInUse(row.path, sessionPaths: sessionPaths, fileSystem: fileSystem) {
            throw CleanerError.notSafe(path: row.path, [.sessionActive])
        }
        let target = (row.path as NSString).appendingPathComponent("node_modules")
        guard fileSystem.exists(target) else { throw CleanerError.worktreeGone(target) }
        try trash(target)
    }

    public func clean(_ entry: CacheEntry) async throws {
        switch entry.action {
        case .reportOnly:
            throw CleanerError.reportOnly(entry.title)
        case .trashContents:
            guard let path = entry.path else { throw CleanerError.reportOnly(entry.title) }
            // A tool that was never installed has no cache: already clean, not a failure.
            guard fileSystem.exists(path) else { return }
            try checkNotProtected(path)
            for child in try fileSystem.contents(of: path) {
                try trash(child)
            }
        case let .command(command):
            guard let tool = command.candidates.first(where: fileSystem.isExecutable) else {
                throw CleanerError.toolMissing(command.display)
            }
            _ = try await run(tool, command.arguments)
        }
    }

    private func reinspect(_ row: WorktreeRow) async throws -> WorktreeRow {
        guard let fresh = try await scanner.inspect(repo: row.repo, path: row.path) else {
            throw CleanerError.worktreeGone(row.path)
        }
        return fresh
    }

    private func removeWithGit(_ row: WorktreeRow) async throws {
        // An absolute path can never be read as an option by git.
        guard row.path.hasPrefix("/") else { throw CleanerError.worktreeGone(row.path) }
        // git checks the tree with a status of its own, run in the worktree.
        _ = try await runGit(
            in: row.repo.path, ["worktree", "remove", row.path], readingContentOf: row.path)
    }

    private func orphanCommits(_ path: String) async throws -> [String] {
        let data = try await runGit(in: path, [
            "log", "--oneline", "HEAD", "--not", "--branches", "--remotes",
        ])
        return String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isNewline).map(String.init)
    }

    private func trash(_ path: String) throws {
        try checkNotProtected(path)
        try fileSystem.trash(path)
    }

    private func checkNotProtected(_ path: String) throws {
        if let protected = CacheCatalog.protectedConflict(
            for: path, home: home, fileSystem: fileSystem)
        {
            throw CleanerError.protectedPath(path: protected.path, reason: protected.reason)
        }
    }

    private func run(_ executable: String, _ arguments: [String]) async throws -> Data {
        try CommandPolicy.check(arguments)
        do {
            return try await runner.run(executable, arguments)
        } catch let ProcessRunnerError.nonZeroExit(command, _, stderr, _) {
            throw CleanerError.refused(command: command, message: stderr)
        }
    }

    private func runGit(
        in directory: String, _ arguments: [String], readingContentOf worktree: String? = nil
    ) async throws -> Data {
        try CommandPolicy.check(arguments)
        do {
            var filters: GitCommand.FilterBlanks?
            if let worktree { filters = try await git.filterBlanks(of: worktree) }
            return try await git.run(in: directory, arguments, filters: filters)
        } catch let ProcessRunnerError.nonZeroExit(command, _, stderr, _) {
            throw CleanerError.refused(command: command, message: stderr)
        }
    }
}
