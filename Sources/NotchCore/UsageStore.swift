import Foundation

public struct UsageReport: Sendable, Equatable {
    public let summary: UsageSummary
    /// Things the view should mention, such as an unreadable plan file. Empty when all is well.
    public let problems: [String]

    /// Shows the statusLine limits in place of the desktop app's plan file when they are newer,
    /// which they are for anyone using only the CLI. Windows that reset before `now` are left
    /// out, since Claude Code may not post again until the next turn.
    public func preferring(_ limits: PlanLimits?, now: Date) -> UsageReport {
        guard let limits = limits?.dropping(expiredAt: now), limits.agent == .claude,
            limits.fiveHour != nil || limits.weekly != nil,
            limits.observedAt > summary.plan?.sampledAt ?? .distantPast
        else { return self }
        let plan = PlanUsage(
            sampledAt: limits.observedAt,
            fiveHourPercent: limits.fiveHour.map { Int($0.usedPercent.rounded(.down)) },
            sevenDayPercent: limits.weekly.map { Int($0.usedPercent.rounded(.down)) })
        let old = summary
        return UsageReport(
            summary: UsageSummary(
                today: old.today, week: old.week, block: old.block, limits: old.limits, plan: plan),
            problems: problems)
    }
}

/// Keeps token entries and limit hits from Claude Code transcripts, reading each file only past
/// the byte offset it reached last time. The first pass over a week of transcripts reads about
/// 2 GB; the cache file lets a relaunch skip that.
public actor UsageStore {
    private let projectsRoot: URL
    private let planURL: URL
    private let cacheURL: URL?
    private let fileManager = FileManager.default

    private var cursors: [String: FileCursor] = [:]
    private var entries: [String: TokenEntry] = [:]
    private var hits: [String: LimitHit] = [:]
    private var loadedCache = false

    /// Eight days so the rolling seven-day total still has every entry right after midnight.
    static let retention: TimeInterval = 8 * 86400
    private static let chunkSize = 8 << 20
    // 2: TokenEntry gained cacheWrite1h, so entries cached by version 1 are read again.
    private static let cacheVersion = 2

    public static var defaultProjectsRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
    }

    public static var defaultCacheURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ShibaNotch/usage-cache.json")
    }

    public init(
        projectsRoot: URL = defaultProjectsRoot,
        planURL: URL = PlanUsageFile.defaultURL,
        cacheURL: URL? = defaultCacheURL
    ) {
        self.projectsRoot = projectsRoot
        self.planURL = planURL
        self.cacheURL = cacheURL
    }

    public func refresh(now: Date, calendar: Calendar = .current) -> UsageReport {
        var problems: [String] = []
        if !loadedCache { loadCache() }
        let changed = scanTranscripts(now: now, problems: &problems)
        prune(now: now)
        if changed { saveCache(problems: &problems) }
        let plan = readPlan(problems: &problems)
        let summary = UsageSummary.make(
            entries: Array(entries.values), hits: Array(hits.values),
            plan: plan, now: now, calendar: calendar)
        return UsageReport(summary: summary, problems: problems)
    }

    private func scanTranscripts(now: Date, problems: inout [String]) -> Bool {
        let cutoff = now.addingTimeInterval(-Self.retention)
        let files = recentTranscripts(since: cutoff)
        var changed = false
        var unreadable = 0
        for file in files {
            do {
                changed = try readNewLines(of: file) || changed
            } catch {
                unreadable += 1
            }
        }
        // Files that went quiet past the retention window no longer need a cursor.
        let live = Set(files.map(\.path))
        if cursors.keys.contains(where: { !live.contains($0) }) {
            cursors = cursors.filter { live.contains($0.key) }
            changed = true
        }
        if unreadable > 0 {
            problems.append("\(unreadable) transcript file(s) could not be read")
        }
        return changed
    }

    private func recentTranscripts(since cutoff: Date) -> [TranscriptFile] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey, .fileSizeKey]
        guard let walker = fileManager.enumerator(
            at: projectsRoot, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        else { return [] }
        var files: [TranscriptFile] = []
        for case let url as URL in walker where url.pathExtension == "jsonl" {
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true,
                  let modified = values.contentModificationDate, modified >= cutoff,
                  let size = values.fileSize,
                  let inode = (try? fileManager.attributesOfItem(atPath: url.path))?[
                      .systemFileNumber] as? UInt64
            else { continue }
            files.append(TranscriptFile(path: url.path, inode: inode, size: UInt64(size)))
        }
        return files
    }

    /// Returns whether the cursor moved. Consumes only whole lines, so a line Claude Code is
    /// still writing is read next time.
    private func readNewLines(of file: TranscriptFile) throws -> Bool {
        var cursor = cursors[file.path] ?? FileCursor(inode: file.inode, offset: 0)
        // A replaced or truncated file starts over; dedup keys keep its entries counted once.
        if cursor.inode != file.inode || file.size < cursor.offset {
            cursor = FileCursor(inode: file.inode, offset: 0)
        }
        guard file.size > cursor.offset else {
            cursors[file.path] = cursor
            return false
        }
        let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: file.path))
        defer { try? handle.close() }
        try handle.seek(toOffset: cursor.offset)
        var pending = Data()
        var reading = true
        while reading {
            // FileHandle returns autoreleased buffers. Without a pool per chunk, a cold pass
            // keeps every 8 MB chunk alive until the refresh returns: a 2 GB peak.
            reading = try autoreleasepool {
                guard let chunk = try handle.read(upToCount: Self.chunkSize), !chunk.isEmpty
                else { return false }
                pending.append(chunk)
                guard let lastNewline = pending.lastIndex(of: 0x0A) else { return true }
                let complete = pending[pending.startIndex...lastNewline]
                UsageLine.scan(complete) { absorb($0) }
                cursor.offset += UInt64(complete.count)
                pending = Data(pending[pending.index(after: lastNewline)...])
                return true
            }
        }
        let advanced = cursor.offset != cursors[file.path]?.offset
        cursors[file.path] = cursor
        return advanced
    }

    @discardableResult
    private func absorb(_ line: UsageLine?) -> Bool {
        switch line {
        case let .tokens(entry)?:
            guard entries[entry.key] == nil else { return false }
            entries[entry.key] = entry
            return true
        case let .limit(hit)?:
            let key = "\(hit.window.rawValue)|\(hit.resetsAt.timeIntervalSince1970)"
            guard hits[key] == nil else { return false }
            hits[key] = hit
            return true
        case nil:
            return false
        }
    }

    private func prune(now: Date) {
        let cutoff = now.addingTimeInterval(-Self.retention)
        entries = entries.filter { $0.value.date >= cutoff }
        hits = hits.filter { $0.value.resetsAt >= cutoff }
    }

    private func readPlan(problems: inout [String]) -> PlanUsage? {
        guard let data = try? Data(contentsOf: planURL) else { return nil }
        do {
            return try PlanUsageFile.latest(from: data)
        } catch {
            problems.append("Plan limits unavailable: \(error)")
            return nil
        }
    }

    private func loadCache() {
        loadedCache = true
        guard let cacheURL, let data = try? Data(contentsOf: cacheURL),
              let cache = try? JSONDecoder().decode(UsageCache.self, from: data),
              cache.version == Self.cacheVersion
        else { return }
        cursors = cache.cursors
        for entry in cache.entries { entries[entry.key] = entry }
        for hit in cache.hits { absorb(.limit(hit)) }
    }

    private func saveCache(problems: inout [String]) {
        guard let cacheURL else { return }
        let cache = UsageCache(
            version: Self.cacheVersion, cursors: cursors,
            entries: Array(entries.values), hits: Array(hits.values))
        do {
            try fileManager.createDirectory(
                at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(cache).write(to: cacheURL, options: [.atomic])
        } catch {
            problems.append("Could not save usage cache: \(error.localizedDescription)")
        }
    }
}

private struct TranscriptFile {
    let path: String
    let inode: UInt64
    let size: UInt64
}

private struct FileCursor: Codable {
    var inode: UInt64
    var offset: UInt64
}

private struct UsageCache: Codable {
    let version: Int
    let cursors: [String: FileCursor]
    let entries: [TokenEntry]
    let hits: [LimitHit]
}
