import Foundation

/// Limits and token entries from Codex rollout logs
/// (`~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl`, `event_msg` lines of type `token_count`).
/// Only the date folders of the last eight days are listed, so old history is never walked.
public struct CodexUsageReader: Sendable {
    public let sessionsDirectory: URL
    static let tailBytes = 256 * 1024
    static let maxFilesForLimits = 20
    static let window: TimeInterval = 7 * 86400
    private var files = TailedFiles()
    /// Keyed by `TokenEntry.key`; the value also names the rollout it came from.
    private var entries: [String: (file: String, entry: TokenEntry)] = [:]
    /// The model of each rollout's latest `turn_context`; `token_count` lines carry none.
    private var models: [String: String] = [:]

    public static var defaultSessionsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/sessions", isDirectory: true)
    }

    public init(sessionsDirectory: URL = CodexUsageReader.defaultSessionsDirectory) {
        self.sessionsDirectory = sessionsDirectory
    }

    public var readErrors: [String: String] { files.errors }

    /// The newest `rate_limits` found by reading backwards from the end of the most recently
    /// modified rollouts, with windows whose reset time has passed dropped (both can be nil).
    /// nil when no rollout of the last eight days has one (not every Codex run writes
    /// `token_count`).
    public func latestLimits(now: Date = Date(), calendar: Calendar = .current) -> PlanLimits? {
        let newestFirst = rollouts(now: now, calendar: calendar)
            .compactMap { url in FileStamp(url).map { (url, $0.modified) } }
            .sorted { $0.1 > $1.1 }
            .prefix(Self.maxFilesForLimits)
        for (url, _) in newestFirst {
            guard let lines = try? JSONLines.tail(url, maxBytes: Self.tailBytes) else { continue }
            for line in lines {
                if let limits = Self.limits(from: line) {
                    return limits.dropping(expiredAt: now)
                }
            }
        }
        return nil
    }

    /// Token entries from the last seven days, one per model turn, for
    /// `UsageSummary.make(entries:hits:plan:now:)`. Codex input counts include cached input, so
    /// cached tokens are moved to `cacheRead`. Only lines appended since the last call are read.
    public mutating func refreshEntries(now: Date = Date(), calendar: Calendar = .current)
        -> [TokenEntry]
    {
        let since = now.addingTimeInterval(-Self.window)
        let recent = rollouts(now: now, calendar: calendar)
            .filter { (FileStamp($0)?.modified ?? .distantPast) >= since }
        var entries = self.entries
        var models = self.models
        files.readAppended(
            containing: [#""token_count""#, #""turn_context""#],
            recent,
            onReset: { path in
                entries = entries.filter { $0.value.file != path }
                models.removeValue(forKey: path)
            },
            line: { path, line in
                if let model = Self.turnModel(from: line) {
                    models[path] = model
                } else if let entry = Self.entry(from: line, file: path, model: models[path]) {
                    entries[entry.key] = (path, entry)
                }
            }
        )
        entries = entries.filter { $0.value.entry.date >= since }
        self.entries = entries
        self.models = models
        return entries.values.map(\.entry).sorted { $0.date < $1.date }
    }

    private func rollouts(now: Date, calendar: Calendar) -> [URL] {
        var result: [URL] = []
        for daysBack in 0...7 {
            guard let day = calendar.date(byAdding: .day, value: -daysBack, to: now) else {
                continue
            }
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            guard let year = parts.year, let month = parts.month, let dayOfMonth = parts.day
            else { continue }
            let folder = sessionsDirectory
                .appendingPathComponent(String(format: "%04d", year), isDirectory: true)
                .appendingPathComponent(String(format: "%02d", month), isDirectory: true)
                .appendingPathComponent(String(format: "%02d", dayOfMonth), isDirectory: true)
            result += LogDirectory.files(in: folder, suffix: ".jsonl", modifiedSince: .distantPast)
                .filter { $0.lastPathComponent.hasPrefix("rollout-") }
        }
        return result
    }

    private struct Line: Decodable {
        let timestamp: String?
        let type: String?
        let payload: Payload?
    }

    private struct Payload: Decodable {
        let type: String?
        let model: String?
        let info: Info?
        let rateLimits: RateLimits?
        enum CodingKeys: String, CodingKey {
            case type, model, info
            case rateLimits = "rate_limits"
        }
    }

    private struct Info: Decodable {
        let total: Usage?
        let last: Usage?
        enum CodingKeys: String, CodingKey {
            case total = "total_token_usage"
            case last = "last_token_usage"
        }
    }

    private struct Usage: Decodable {
        let inputTokens: Int?
        let cachedInputTokens: Int?
        let cacheWriteInputTokens: Int?
        let outputTokens: Int?
        let totalTokens: Int?
        enum CodingKeys: String, CodingKey {
            case inputTokens = "input_tokens"
            case cachedInputTokens = "cached_input_tokens"
            case cacheWriteInputTokens = "cache_write_input_tokens"
            case outputTokens = "output_tokens"
            case totalTokens = "total_tokens"
        }
    }

    private struct RateLimits: Decodable {
        let primary: Window?
        let secondary: Window?
        let planType: String?
        enum CodingKeys: String, CodingKey {
            case primary, secondary
            case planType = "plan_type"
        }
    }

    private struct Window: Decodable {
        let usedPercent: Double?
        let windowMinutes: Int?
        let resetsAt: Double?
        enum CodingKeys: String, CodingKey {
            case usedPercent = "used_percent"
            case windowMinutes = "window_minutes"
            case resetsAt = "resets_at"
        }

        var gauge: LimitGauge? {
            guard let usedPercent else { return nil }
            return LimitGauge(
                usedPercent: usedPercent,
                resetsAt: resetsAt.map(Date.init(timeIntervalSince1970:)),
                windowMinutes: windowMinutes
            )
        }
    }

    private static func tokenCount(_ line: Data) -> (Date, Payload)? {
        guard JSONLines.contains(line, #""token_count""#),
            let decoded = try? JSONDecoder().decode(Line.self, from: line),
            decoded.type == "event_msg", let payload = decoded.payload,
            payload.type == "token_count",
            let at = decoded.timestamp.flatMap(JSONLines.date)
        else { return nil }
        return (at, payload)
    }

    static func limits(from line: Data) -> PlanLimits? {
        guard let (at, payload) = tokenCount(line), let rateLimits = payload.rateLimits
        else { return nil }
        var fiveHour: LimitGauge?
        var weekly: LimitGauge?
        // Codex sends the 5-hour window as primary and the weekly one as secondary; the window
        // length decides when it is stated, position only when it is not.
        for (window, isPrimary) in [(rateLimits.primary, true), (rateLimits.secondary, false)] {
            guard let limit = window?.gauge else { continue }
            switch limit.windowMinutes {
            case 300: fiveHour = limit
            case 10_080: weekly = limit
            default: if isPrimary { fiveHour = limit } else { weekly = limit }
            }
        }
        guard fiveHour != nil || weekly != nil else { return nil }
        return PlanLimits(
            agent: .codex,
            fiveHour: fiveHour,
            weekly: weekly,
            planType: rateLimits.planType,
            observedAt: at
        )
    }

    private static func turnModel(from line: Data) -> String? {
        guard JSONLines.contains(line, #""turn_context""#),
            let decoded = try? JSONDecoder().decode(Line.self, from: line),
            decoded.type == "turn_context"
        else { return nil }
        return decoded.payload?.model
    }

    /// Keyed by the file's running total, so a repeated event for one turn counts once.
    static func entry(from line: Data, file: String, model: String?) -> TokenEntry? {
        guard let (at, payload) = tokenCount(line), let last = payload.info?.last,
            let total = payload.info?.total?.totalTokens
        else { return nil }
        let cached = last.cachedInputTokens ?? 0
        return TokenEntry(
            key: "\(file)#\(total)",
            date: at,
            model: model ?? "codex",
            input: max((last.inputTokens ?? 0) - cached, 0),
            output: last.outputTokens ?? 0,
            cacheWrite: last.cacheWriteInputTokens ?? 0,
            cacheRead: cached
        )
    }
}
