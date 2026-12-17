import Foundation

public struct TokenTally: Sendable, Equatable {
    public private(set) var total = 0
    /// Sorted by tokens, largest first.
    public private(set) var byModel: [(model: String, tokens: Int)] = []
    /// From list prices (`ModelPricing`), not a bill: plan use is not charged per token. Nil
    /// when no entry has a known price.
    public private(set) var estimatedCostUSD: Double?
    /// Tokens whose model has no price, so the estimate leaves them out.
    public private(set) var unpricedTokens = 0

    public init() {}

    init(_ entries: some Sequence<TokenEntry>, pricing: ModelPricing = .claudeListPrices) {
        var perModel: [String: Int] = [:]
        for entry in entries {
            total += entry.total
            perModel[entry.model, default: 0] += entry.total
            if let cost = pricing.cost(of: entry) {
                estimatedCostUSD = (estimatedCostUSD ?? 0) + cost
            } else {
                unpricedTokens += entry.total
            }
        }
        byModel = perModel
            .map { (model: $0.key, tokens: $0.value) }
            .sorted { ($0.tokens, $1.model) > ($1.tokens, $0.model) }
    }

    public static func == (lhs: TokenTally, rhs: TokenTally) -> Bool {
        lhs.total == rhs.total
            && lhs.estimatedCostUSD == rhs.estimatedCostUSD
            && lhs.unpricedTokens == rhs.unpricedTokens
            && lhs.byModel.map(\.model) == rhs.byModel.map(\.model)
            && lhs.byModel.map(\.tokens) == rhs.byModel.map(\.tokens)
    }
}

/// A 5-hour window of activity, as the notch estimates it.
public struct UsageBlock: Sendable, Equatable {
    public let start: Date
    public let end: Date
    public let tokens: TokenTally
}

public struct UsageSummary: Sendable, Equatable {
    public let today: TokenTally
    public let week: TokenTally
    /// Nil when no block is open at `now`.
    public let block: UsageBlock?
    /// Limits still in force at `now`, keyed by window, with the server's reset time.
    public let limits: [LimitWindow: Date]
    public let plan: PlanUsage?

    public static let blockLength: TimeInterval = 5 * 3600
    public static let weekLength: TimeInterval = 7 * 86400

    public static func make(
        entries: [TokenEntry],
        hits: [LimitHit],
        plan: PlanUsage?,
        now: Date,
        calendar: Calendar = .current
    ) -> UsageSummary {
        let past = entries.filter { $0.date <= now }
        let startOfDay = calendar.startOfDay(for: now)
        let weekStart = now.addingTimeInterval(-weekLength)
        let limits = activeLimits(hits: hits, now: now)
        return UsageSummary(
            today: TokenTally(past.lazy.filter { $0.date >= startOfDay }),
            week: TokenTally(past.lazy.filter { $0.date > weekStart }),
            block: currentBlock(
                past, fiveHourReset: limits[.fiveHour], now: now, calendar: calendar),
            limits: limits,
            plan: plan)
    }

    /// When the server reported a 5-hour reset, its window is exact. Otherwise this follows
    /// ccusage's estimate (ccusage.com/guide/blocks-reports): a block opens at the first
    /// request after the previous one closed, floored to the hour, and lasts five hours.
    static func currentBlock(
        _ entries: [TokenEntry], fiveHourReset: Date?, now: Date, calendar: Calendar
    ) -> UsageBlock? {
        if let end = fiveHourReset {
            let start = end.addingTimeInterval(-blockLength)
            return UsageBlock(
                start: start, end: end,
                tokens: TokenTally(entries.lazy.filter { $0.date >= start && $0.date < end }))
        }
        var start: Date?
        for date in entries.map(\.date).sorted() {
            if let open = start, date < open.addingTimeInterval(blockLength) { continue }
            start = calendar.dateInterval(of: .hour, for: date)?.start ?? date
        }
        guard let start, now < start.addingTimeInterval(blockLength) else { return nil }
        let end = start.addingTimeInterval(blockLength)
        return UsageBlock(
            start: start, end: end,
            tokens: TokenTally(entries.lazy.filter { $0.date >= start }))
    }

    /// Which limits still block requests at `now`, and when each one lifts.
    static func activeLimits(hits: [LimitHit], now: Date) -> [LimitWindow: Date] {
        // The latest reset wins: a later hit in the same window can only push the lift later.
        var limits: [LimitWindow: Date] = [:]
        for hit in hits where hit.resetsAt > now {
            limits[hit.window] = max(limits[hit.window] ?? hit.resetsAt, hit.resetsAt)
        }
        return limits
    }
}

public enum ModelName {
    /// "claude-opus-5-5" → "Opus 5.5", "claude-sonnet-4-20250514" → "Sonnet 4". Ids that do not
    /// follow the family-major-minor shape come back without the "claude-" prefix.
    public static func short(_ id: String) -> String {
        let parts = id.split(separator: "-").map(String.init)
        guard parts.count >= 3, parts[0] == "claude", Int(parts[1]) == nil,
              let major = Int(parts[2])
        else {
            return id.hasPrefix("claude-") ? String(id.dropFirst("claude-".count)) : id
        }
        let family = parts[1].prefix(1).uppercased() + parts[1].dropFirst()
        if parts.count >= 4, parts[3].count <= 2, let minor = Int(parts[3]) {
            return "\(family) \(major).\(minor)"
        }
        return "\(family) \(major)"
    }
}
