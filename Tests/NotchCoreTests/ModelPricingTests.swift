import Foundation
import Testing

@testable import NotchCore

@Suite struct ModelPricingTests {
    let pricing = ModelPricing.claudeListPrices

    func entry(
        model: String = "claude-opus-5-5",
        input: Int = 0,
        output: Int = 0,
        cacheWrite: Int = 0,
        cacheWrite1h: Int = 0,
        cacheRead: Int = 0
    ) -> TokenEntry {
        TokenEntry(
            key: "k", date: Date(timeIntervalSince1970: 0), model: model,
            input: input, output: output, cacheWrite: cacheWrite, cacheWrite1h: cacheWrite1h,
            cacheRead: cacheRead)
    }

    @Test func datedModelIdFindsItsFamily() {
        #expect(pricing.price(for: "claude-haiku-4-5-20251001")?.input == 1)
        #expect(pricing.price(for: "claude-opus-5-5")?.input == 4)
        #expect(pricing.price(for: "claude-opus-5-20260101")?.input == 5)
        #expect(pricing.price(for: "claude-opus-55") == nil)
        #expect(pricing.price(for: "gpt-5.5") == nil)
    }

    @Test func costUsesEachTokenKindAndCacheTTL() throws {
        // claude-opus-5-5: $4 in, $20 out, $0.20 cache read, $5 5m write, $8 1h write per MTok.
        let cost = try #require(pricing.cost(of: entry(
            input: 1_000_000, output: 1_000_000, cacheWrite: 2_000_000, cacheWrite1h: 1_000_000,
            cacheRead: 1_000_000)))
        #expect(abs(cost - (4 + 20 + 0.20 + 5 + 8)) < 1e-9)
    }

    @Test func haikuPromptsOver100kTokensUseTheHigherPrices() throws {
        #expect(pricing.price(for: "claude-haiku-5-5", promptTokens: 100_000)?.input == 0.10)
        #expect(pricing.price(for: "claude-haiku-5-5", promptTokens: 100_001)?.input == 0.50)
        #expect(pricing.price(for: "claude-opus-5-5", promptTokens: 900_000)?.input == 4)
        let cost = try #require(pricing.cost(of: entry(
            model: "claude-haiku-5-5", input: 1, output: 1_000_000, cacheRead: 100_000)))
        #expect(abs(cost - (2.50 + 0.1 * 0.05 + 0.000_000_5)) < 1e-9)
    }

    @Test func tallyAddsKnownPricesAndCountsTheRestAsUnpriced() throws {
        let tally = TokenTally([
            entry(input: 1_000_000),
            entry(model: "gpt-5.5", input: 300),
        ])
        #expect(tally.estimatedCostUSD == 4)
        #expect(tally.unpricedTokens == 300)
        #expect(TokenTally([entry(model: "gpt-5.5", input: 1)]).estimatedCostUSD == nil)
    }

    @Test func transcriptLineKeepsTheOneHourCacheWrites() throws {
        let line = #"{"type":"assistant","timestamp":"2026-12-17T10:00:00.000Z","requestId":"r","#
            + #""message":{"id":"m","model":"claude-opus-5-5","usage":{"input_tokens":1,"#
            + #""cache_creation_input_tokens":300,"cache_read_input_tokens":0,"output_tokens":2,"#
            + #""cache_creation":{"ephemeral_1h_input_tokens":200,"#
            + #""ephemeral_5m_input_tokens":100}}}}"#
        guard case .tokens(let parsed) = UsageLine.parse(Data(line.utf8)) else {
            Issue.record("line did not parse as tokens")
            return
        }
        #expect(parsed.cacheWrite == 300)
        #expect(parsed.cacheWrite1h == 200)
    }
}
