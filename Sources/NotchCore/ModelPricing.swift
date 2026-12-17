import Foundation

/// US dollars per million tokens.
public struct TokenPrice: Sendable, Equatable {
    public var input: Double
    public var output: Double
    public var cacheRead: Double
    public var cacheWrite5m: Double
    public var cacheWrite1h: Double

    /// Cache writes cost 1.25× input for the 5-minute TTL and 2× for the 1-hour TTL.
    public init(input: Double, output: Double, cacheRead: Double) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        cacheWrite5m = input * 1.25
        cacheWrite1h = input * 2
    }
}

/// Claude list prices for the cost estimate; a model id not listed here gets no price, and its
/// messages are counted as unpriced. First-party API rates from
/// https://platform.claude.com/docs/en/about-claude/pricing, read 2026-12-17.
public struct ModelPricing: Sendable, Equatable {
    public var prices: [String: TokenPrice]
    /// Prices for a request whose prompt (input plus cache reads and writes) is over
    /// `longPromptThreshold` tokens; only Claude Haiku 5.5 has them.
    public var longPromptPrices: [String: TokenPrice]
    public static let longPromptThreshold = 100_000

    public init(prices: [String: TokenPrice], longPromptPrices: [String: TokenPrice] = [:]) {
        self.prices = prices
        self.longPromptPrices = longPromptPrices
    }

    public static let claudeListPrices = ModelPricing(
        prices: [
            "claude-fable-5-2": TokenPrice(input: 8, output: 40, cacheRead: 0.20),
            "claude-mythos-5-2": TokenPrice(input: 8, output: 40, cacheRead: 0.20),
            "claude-fable-5-1": TokenPrice(input: 10, output: 50, cacheRead: 0.25),
            "claude-mythos-5-1": TokenPrice(input: 10, output: 50, cacheRead: 0.25),
            "claude-fable-5": TokenPrice(input: 10, output: 50, cacheRead: 1.00),
            "claude-mythos-5": TokenPrice(input: 10, output: 50, cacheRead: 1.00),
            "claude-opus-5-5": TokenPrice(input: 4, output: 20, cacheRead: 0.20),
            "claude-opus-5": TokenPrice(input: 5, output: 25, cacheRead: 0.50),
            "claude-opus-4-8": TokenPrice(input: 5, output: 25, cacheRead: 0.50),
            "claude-opus-4-7": TokenPrice(input: 5, output: 25, cacheRead: 0.50),
            "claude-opus-4-6": TokenPrice(input: 5, output: 25, cacheRead: 0.50),
            "claude-opus-4-5": TokenPrice(input: 5, output: 25, cacheRead: 0.50),
            "claude-sonnet-5-5": TokenPrice(input: 2, output: 10, cacheRead: 0.10),
            "claude-sonnet-5": TokenPrice(input: 2, output: 10, cacheRead: 0.20),
            "claude-sonnet-4-6": TokenPrice(input: 3, output: 15, cacheRead: 0.30),
            "claude-sonnet-4-5": TokenPrice(input: 3, output: 15, cacheRead: 0.30),
            "claude-haiku-5-5": TokenPrice(input: 0.10, output: 0.50, cacheRead: 0.01),
            "claude-haiku-4-5": TokenPrice(input: 1, output: 5, cacheRead: 0.10),
        ],
        longPromptPrices: [
            "claude-haiku-5-5": TokenPrice(input: 0.50, output: 2.50, cacheRead: 0.05)
        ]
    )

    /// Exact id first, then the longest listed id that prefixes it at a `-` boundary, so a dated
    /// id such as `claude-haiku-4-5-20251001` finds `claude-haiku-4-5`.
    public func price(for model: String, promptTokens: Int = 0) -> TokenPrice? {
        guard let family = family(of: model) else { return nil }
        if promptTokens > Self.longPromptThreshold, let long = longPromptPrices[family] {
            return long
        }
        return prices[family]
    }

    private func family(of model: String) -> String? {
        if prices[model] != nil { return model }
        return prices.keys
            .filter { model.hasPrefix($0 + "-") }
            .max { $0.count < $1.count }
    }

    public func cost(of entry: TokenEntry) -> Double? {
        let prompt = entry.input + entry.cacheRead + entry.cacheWrite
        guard let price = price(for: entry.model, promptTokens: prompt) else { return nil }
        let write5m = max(entry.cacheWrite - entry.cacheWrite1h, 0)
        let write1h = entry.cacheWrite - write5m
        let dollars = Double(entry.input) * price.input
            + Double(entry.output) * price.output
            + Double(entry.cacheRead) * price.cacheRead
            + Double(write5m) * price.cacheWrite5m
            + Double(write1h) * price.cacheWrite1h
        return dollars / 1_000_000
    }
}
