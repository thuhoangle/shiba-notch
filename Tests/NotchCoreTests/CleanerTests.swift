import Foundation
import Testing
@testable import NotchCore

private let home = "/Users/me"
private let wt = "/r/app/.claude/worktrees/feat"
private let loose = "/r/app/.claude/worktrees/loose"

private struct Harness {
    let git: FakeGit
    let runner: GuardedRunner
    let fs: FakeFileSystem
    let cleaner: Cleaner
    let scanner: WorktreeScanner

    init(prs: [String: SessionPR] = ["feat": FakePRs.pr(3, .merged)]) {
        let git = FakeGit([
            wt: .init(branch: "feat", upstream: "feat"),
            loose: .init(branch: nil, orphans: ["abc123 wip: try the thing"]),
        ])
        let runner = GuardedRunner { args in
            ["store", "cleanup", "simctl"].contains(args.first ?? "") ? "" : try git.respond(args)
        }
        let fs = FakeFileSystem(
            existing: [FakeGit.repoPath, wt + "/node_modules"],
            executables: ["/opt/homebrew/bin/brew", "/usr/bin/xcrun", "/opt/homebrew/bin/pnpm"])
        let scanner = WorktreeScanner(
            runner: runner, fileSystem: fs, prLookup: FakePRs(byBranch: prs))
        self.git = git
        self.runner = runner
        self.fs = fs
        self.scanner = scanner
        cleaner = Cleaner(runner: runner, fileSystem: fs, scanner: scanner, home: home)
    }

    func row(_ path: String) async throws -> WorktreeRow {
        try #require(try await scanner.inspect(repo: fakeRepo, path: path))
    }

    var removals: [[String]] { runner.calls.filter { $0.contains("remove") } }
}

@Suite struct RemoveWorktreeTests {
    @Test func safeRowRunsPlainWorktreeRemove() async throws {
        let h = Harness()
        try await h.cleaner.removeWorktree(try await h.row(wt), sessionPaths: [])
        #expect(h.removals == [["/usr/bin/git", "-C", "/r/app", "worktree", "remove", wt]])
    }

    @Test func commitMadeAfterTheScanBlocksRemoval() async throws {
        let h = Harness()
        let scanned = try await h.row(wt)
        h.git.update(wt) { $0.unpushed = 1 }
        await #expect(throws: CleanerError.notSafe(path: wt, [.unpushed(1)])) {
            try await h.cleaner.removeWorktree(scanned, sessionPaths: [])
        }
        #expect(h.removals.isEmpty)
    }

    @Test func liveSessionBlocksRemoval() async throws {
        let h = Harness()
        await #expect(throws: CleanerError.notSafe(path: wt, [.sessionActive])) {
            try await h.cleaner.removeWorktree(try await h.row(wt), sessionPaths: [wt + "/src"])
        }
        #expect(h.removals.isEmpty)
    }

    @Test func openPRBlocksRemoval() async throws {
        let h = Harness(prs: ["feat": FakePRs.pr(3, .open)])
        await #expect(throws: CleanerError.notSafe(path: wt, [.prOpen])) {
            try await h.cleaner.removeWorktree(try await h.row(wt), sessionPaths: [])
        }
    }

    @Test func gitRefusalIsShownNotRetried() async throws {
        let h = Harness()
        h.git.removeRefusal.withLock { $0 = "fatal: '\(wt)' contains modified files" }
        await #expect(throws: CleanerError.refused(
            command: "/usr/bin/git -C /r/app worktree remove \(wt)",
            message: "fatal: '\(wt)' contains modified files")) {
            try await h.cleaner.removeWorktree(try await h.row(wt), sessionPaths: [])
        }
        #expect(h.removals.count == 1)
    }

    @Test func worktreeGoneSinceTheScan() async throws {
        let h = Harness()
        let scanned = try await h.row(wt)
        h.git.trees.withLock { $0[wt] = nil }
        await #expect(throws: CleanerError.worktreeGone(wt)) {
            try await h.cleaner.removeWorktree(scanned, sessionPaths: [])
        }
    }
}

@Suite struct IgnoredFilesRemovalTests {
    @Test func shownIgnoredFilesAllowRemoval() async throws {
        let h = Harness()
        h.git.update(wt) { $0.ignored = [".env.local"] }
        let shown = try await h.cleaner.ignoredFiles(wt)
        #expect(shown == [".env.local"])
        let row = try await h.row(wt)
        try await h.cleaner.removeWorktree(row, sessionPaths: [], shownIgnored: shown)
        #expect(h.removals.count == 1)
    }

    @Test func unshownIgnoredFileBlocksRemoval() async throws {
        let h = Harness()
        let shown = try await h.cleaner.ignoredFiles(wt)
        h.git.update(wt) { $0.ignored = ["notes/db.sqlite"] }
        await #expect(throws: CleanerError.ignoredFilesChanged(wt)) {
            try await h.cleaner.removeWorktree(
                try await h.row(wt), sessionPaths: [], shownIgnored: shown)
        }
        #expect(h.removals.isEmpty)
    }

    @Test func regenerableIgnoredFilesDoNotCount() async throws {
        let h = Harness()
        h.git.update(wt) { $0.ignored = ["node_modules/", "apps/www/.next/", ".DS_Store"] }
        try await h.cleaner.removeWorktree(try await h.row(wt), sessionPaths: [])
        #expect(h.removals.count == 1)
    }

    @Test func detachedReviewListsIgnoredFilesAndRechecksThem() async throws {
        let h = Harness()
        h.git.update(loose) { $0.ignored = [".env"] }
        let review = try await h.cleaner.reviewDetached(try await h.row(loose))
        #expect(review.ignoredFiles == [".env"])
        h.git.update(loose) { $0.ignored = [".env", "secrets.json"] }
        await #expect(throws: CleanerError.ignoredFilesChanged(loose)) {
            try await h.cleaner.removeDetached(review, typedName: "loose", sessionPaths: [])
        }
        #expect(h.removals.isEmpty)
    }
}

@Suite struct DetachedRemovalTests {
    @Test func reviewListsCommitsOnlyThisHeadHas() async throws {
        let h = Harness()
        let review = try await h.cleaner.reviewDetached(try await h.row(loose))
        #expect(review.orphanCommits == ["abc123 wip: try the thing"])
        #expect(review.needsTypedName)
        #expect(h.runner.calls.contains([
            "/usr/bin/git", "-C", loose, "log", "--oneline", "HEAD", "--not", "--branches",
            "--remotes",
        ]))
    }

    @Test(arguments: [nil, "", "Loose", "loose ", "feat"])
    func orphanCommitsNeedTheExactName(_ typed: String?) async throws {
        let h = Harness()
        let review = try await h.cleaner.reviewDetached(try await h.row(loose))
        await #expect(throws: CleanerError.nameMismatch(expected: "loose")) {
            try await h.cleaner.removeDetached(review, typedName: typed, sessionPaths: [])
        }
        #expect(h.removals.isEmpty)
    }

    @Test func typedNameRemovesIt() async throws {
        let h = Harness()
        let review = try await h.cleaner.reviewDetached(try await h.row(loose))
        try await h.cleaner.removeDetached(review, typedName: "loose", sessionPaths: [])
        #expect(h.removals == [["/usr/bin/git", "-C", "/r/app", "worktree", "remove", loose]])
    }

    @Test func noOrphanCommitsNeedsNoName() async throws {
        let h = Harness()
        h.git.update(loose) { $0.orphans = [] }
        let review = try await h.cleaner.reviewDetached(try await h.row(loose))
        #expect(!review.needsTypedName)
        try await h.cleaner.removeDetached(review, typedName: nil, sessionPaths: [])
        #expect(h.removals.count == 1)
    }

    @Test func commitAddedAfterReviewRequiresANewReview() async throws {
        let h = Harness()
        h.git.update(loose) { $0.orphans = [] }
        let review = try await h.cleaner.reviewDetached(try await h.row(loose))
        h.git.update(loose) { $0.orphans = ["def456 new"] }
        await #expect(throws: CleanerError.reviewOutdated(loose)) {
            try await h.cleaner.removeDetached(review, typedName: nil, sessionPaths: [])
        }
        #expect(h.removals.isEmpty)
    }

    @Test func dirtyOrInUseDetachedIsRefused() async throws {
        let h = Harness()
        let review = try await h.cleaner.reviewDetached(try await h.row(loose))
        h.git.update(loose) { $0.dirty = 2 }
        await #expect(throws: CleanerError.notSafe(path: loose, [.dirty(2), .sessionActive])) {
            try await h.cleaner.removeDetached(review, typedName: "loose", sessionPaths: [loose])
        }
        #expect(h.removals.isEmpty)
    }

    @Test func branchRowCannotTakeTheDetachedPath() async throws {
        let h = Harness()
        await #expect(throws: CleanerError.notDetached(wt)) {
            _ = try await h.cleaner.reviewDetached(try await h.row(wt))
        }
    }
}

@Suite struct NodeModulesAndCacheTests {
    @Test func dropNodeModulesTrashesOnlyThatFolder() async throws {
        let h = Harness()
        try h.cleaner.dropNodeModules(try await h.row(wt), sessionPaths: ["/elsewhere"])
        #expect(h.fs.trashed == [wt + "/node_modules"])
    }

    @Test func dropNodeModulesRefusesALiveSession() async throws {
        let h = Harness()
        #expect(throws: CleanerError.notSafe(path: wt, [.sessionActive])) {
            try h.cleaner.dropNodeModules(safeRowAt(wt), sessionPaths: [wt])
        }
        #expect(h.fs.trashed.isEmpty)
    }

    @Test(arguments: [
        "derived-data", "simulator-caches", "device-support", "cocoapods", "gradle", "npm-cache",
        "yarn-cache",
    ])
    func trashContentsKeepsTheFolder(_ id: String) async throws {
        let h = Harness()
        let cache = try #require(entry(id))
        let folder = try #require(cache.path)
        h.fs.state.withLock {
            $0.existing.insert(folder)
            $0.children[folder] = [folder + "/A-1", folder + "/B-2"]
        }
        try await h.cleaner.clean(cache)
        #expect(h.fs.trashed == [folder + "/A-1", folder + "/B-2"])
        #expect(h.runner.calls.isEmpty)
    }

    @Test func missingCacheFolderIsAlreadyClean() async throws {
        let h = Harness()
        let cache = try #require(entry("cocoapods"))
        #expect(!h.fs.exists(try #require(cache.path)))
        try await h.cleaner.clean(cache)
        #expect(h.fs.trashed.isEmpty && h.runner.calls.isEmpty)
    }

    @Test(arguments: [
        ("pnpm-store", ["/opt/homebrew/bin/pnpm", "store", "prune"]),
        ("homebrew", ["/opt/homebrew/bin/brew", "cleanup", "--prune=all"]),
        ("simulators-unavailable", ["/usr/bin/xcrun", "simctl", "delete", "unavailable"]),
    ])
    func toolOwnedStoresRunTheirOwnTool(_ id: String, _ call: [String]) async throws {
        let h = Harness()
        try await h.cleaner.clean(try #require(entry(id)))
        #expect(h.runner.calls == [call])
        #expect(h.fs.trashed.isEmpty)
    }

    @Test func commandNamesItsToolByFileName() throws {
        let command = CleanCommand(
            candidates: ["/opt/homebrew/bin/pnpm", "/usr/local/bin/pnpm"],
            arguments: ["store", "prune"])
        #expect(command.tool == "pnpm")
        #expect(command.display == "pnpm store prune")
    }

    @Test func missingToolIsReported() async throws {
        let h = Harness()
        h.fs.state.withLock { $0.executables = [] }
        await #expect(throws: CleanerError.toolMissing("brew cleanup --prune=all")) {
            try await h.cleaner.clean(try #require(entry("homebrew")))
        }
    }

    @Test func reportOnlyEntriesHaveNoAction() async throws {
        let h = Harness()
        for item in CacheCatalog.entries(home: home) where item.action == .reportOnly {
            await #expect(throws: CleanerError.reportOnly(item.title)) {
                try await h.cleaner.clean(item)
            }
        }
        #expect(h.runner.calls.isEmpty && h.fs.trashed.isEmpty)
    }

    private func entry(_ id: String) -> CacheEntry? {
        CacheCatalog.entries(home: home).first { $0.id == id }
    }

    private func safeRowAt(_ path: String) -> WorktreeRow {
        let base = safeRow()
        var entry = base.entry
        entry.path = path
        return WorktreeRow(
            repo: base.repo, entry: entry, lastCommitAt: nil, dirtyFiles: 0,
            unpushed: .count(0), pr: base.pr)
    }
}

@Suite struct NeverTouchTests {
    private let fs = FakeFileSystem()

    @Test(arguments: [
        "\(home)/.expo",
        "\(home)/.expo/state.json",
        "\(home)/.cache/huggingface/hub/models--openai--whisper",
        "\(home)/Library/Developer/Xcode/Archives/2026-12-01",
        "\(home)/.cache",
        "\(home)/Library/Developer/Xcode",
        home,
        "/",
    ])
    func protectedPathOrAnAncestorIsRefused(_ path: String) {
        #expect(CacheCatalog.protectedConflict(for: path, home: home, fileSystem: fs) != nil)
    }

    @Test(arguments: [
        "\(home)/.expo-cache",
        "\(home)/.cache/other",
        "\(home)/Library/Developer/Xcode/DerivedData",
        "\(home)/Library/Caches/Homebrew",
    ])
    func neighboursAreAllowed(_ path: String) {
        #expect(CacheCatalog.protectedConflict(for: path, home: home, fileSystem: fs) == nil)
    }

    @Test func symlinkIntoAProtectedPathIsRefused() async throws {
        let h = Harness()
        h.fs.state.withLock {
            $0.symlinks["\(home)/.bun/install/cache"] = "\(home)/.cache/huggingface"
            $0.existing.insert("\(home)/.bun/install/cache")
            $0.children["\(home)/.bun/install/cache"] = ["\(home)/.bun/install/cache/hub"]
        }
        let bun = try #require(CacheCatalog.entries(home: home).first { $0.id == "bun-cache" })
        await #expect(throws: CleanerError.self) { try await h.cleaner.clean(bun) }
        #expect(h.fs.trashed.isEmpty)
    }

    @Test func protectedEntriesAreListedButNeverActionable() {
        let entries = CacheCatalog.entries(home: home)
        let protected = entries.filter { $0.safety == .neverTouch }
        #expect(protected.count == 3)
        #expect(protected.allSatisfy { $0.action == .reportOnly })
        for item in entries where item.action != .reportOnly {
            if let path = item.path {
                #expect(CacheCatalog.protectedConflict(
                    for: path, home: home, fileSystem: fs) == nil, "\(item.id)")
            }
        }
    }

    @Test func noCatalogCommandErasesOrForces() throws {
        for item in CacheCatalog.entries(home: home) {
            if case let .command(command) = item.action {
                try CommandPolicy.check(command.arguments)
            }
        }
    }
}

@Suite struct NoForceTests {
    @Test(arguments: ["--force", "-f", "-F", "--force=yes", "erase", "ERASE"])
    func policyRejects(_ argument: String) {
        #expect(throws: CleanerError.forbiddenArgument(argument)) {
            try CommandPolicy.check(["worktree", "remove", argument, "/p"])
        }
    }

    @Test func policyAllowsTheCommandsTheCleanerRuns() throws {
        try CommandPolicy.check(["-C", "/r", "worktree", "remove", "/r/w"])
        try CommandPolicy.check(["cleanup", "--prune=all"])
        try CommandPolicy.check(["simctl", "delete", "unavailable"])
    }

    /// GuardedRunner fails the test on any forbidden argument; this drives every action,
    /// including the ones git refuses, through it.
    @Test func noActionPathEverPassesForce() async throws {
        let h = Harness()
        try await h.cleaner.removeWorktree(try await h.row(wt), sessionPaths: [])
        h.git.removeRefusal.withLock { $0 = "fatal: contains modified files" }
        _ = try? await h.cleaner.removeWorktree(try await h.row(wt), sessionPaths: [])
        let review = try await h.cleaner.reviewDetached(try await h.row(loose))
        _ = try? await h.cleaner.removeDetached(review, typedName: "loose", sessionPaths: [])
        for item in CacheCatalog.entries(home: home) {
            _ = try? await h.cleaner.clean(item)
        }
        #expect(h.removals.count == 3)
        #expect(h.runner.calls.allSatisfy { call in
            !call.contains { ["-f", "--force", "erase"].contains($0.lowercased()) }
        })
    }
}
