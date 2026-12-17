import Foundation
import Testing

@testable import NotchCore

@Suite struct CodexUsageReaderTests {
    typealias F = RolloutFixtures
    let root = F.temporaryDirectory()

    func rollout(_ day: String, _ name: String) -> URL {
        root.appendingPathComponent("2026/12/\(day)/rollout-\(name).jsonl")
    }

    func minutesAgo(_ minutes: Double) -> Date {
        F.now.addingTimeInterval(-minutes * 60)
    }

    @Test func latestLimitsComeFromTheNewestTokenCount() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try F.write(
            [
                F.codexSessionMeta(at: minutesAgo(30)),
                F.codexTokenCount(at: minutesAgo(20), total: 100, primary: 1, secondary: 10),
                F.codexTokenCount(at: minutesAgo(10), total: 200, primary: 4, secondary: 16),
            ],
            to: rollout("17", "a")
        )
        let reader = CodexUsageReader(sessionsDirectory: root)
        let limits = try #require(reader.latestLimits(now: F.now, calendar: F.utc))
        #expect(limits.agent == .codex)
        #expect(limits.fiveHour?.usedPercent == 4)
        #expect(limits.fiveHour?.windowMinutes == 300)
        #expect(limits.weekly?.usedPercent == 16)
        #expect(limits.weekly?.resetsAt == F.now.addingTimeInterval(3600))
        #expect(limits.planType == "team")
        #expect(limits.observedAt == minutesAgo(10))
    }

    @Test func newerRolloutWithoutTokenCountFallsBackToAnOlderOne() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try F.write(
            [F.codexTokenCount(at: minutesAgo(60 * 24), total: 100, primary: 9)],
            to: rollout("16", "old"),
            modified: minutesAgo(60 * 24)
        )
        try F.write([F.codexSessionMeta(at: minutesAgo(5))], to: rollout("17", "new"))
        let reader = CodexUsageReader(sessionsDirectory: root)
        #expect(reader.latestLimits(now: F.now, calendar: F.utc)?.fiveHour?.usedPercent == 9)
    }

    @Test func truncatedLastLineIsSkippedForLimits() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let newest = F.codexTokenCount(at: minutesAgo(1), total: 300, primary: 50)
        try F.write(
            [F.codexTokenCount(at: minutesAgo(10), total: 200, primary: 4)],
            unterminated: String(newest.prefix(newest.count - 20)),
            to: rollout("17", "a")
        )
        let reader = CodexUsageReader(sessionsDirectory: root)
        #expect(reader.latestLimits(now: F.now, calendar: F.utc)?.fiveHour?.usedPercent == 4)
    }

    @Test func passedResetsAndNullWindowsAreDropped() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try F.write(
            [
                F.codexTokenCount(
                    at: minutesAgo(10),
                    total: 1,
                    primary: 80,
                    secondary: nil,
                    resetsAt: minutesAgo(1)
                )
            ],
            to: rollout("17", "a")
        )
        let reader = CodexUsageReader(sessionsDirectory: root)
        let limits = try #require(reader.latestLimits(now: F.now, calendar: F.utc))
        #expect(limits.fiveHour == nil)
        #expect(limits.weekly == nil)
    }

    @Test func noRolloutsMeansNoLimits() {
        let reader = CodexUsageReader(sessionsDirectory: root)
        #expect(reader.latestLimits(now: F.now, calendar: F.utc) == nil)
    }

    @Test func entriesMoveCachedInputToCacheReadAndCountEachTurnOnce() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let turn = F.codexTokenCount(at: minutesAgo(10), total: 1050)
        let lines = [F.codexSessionMeta(at: minutesAgo(12)), F.codexTurnContext(at: minutesAgo(11)),
            turn, turn]
        try F.write(lines, to: rollout("17", "a"))
        var reader = CodexUsageReader(sessionsDirectory: root)
        let entries = reader.refreshEntries(now: F.now, calendar: F.utc)
        let entry = try #require(entries.first)
        #expect(entries.count == 1)
        #expect(entry.model == "gpt-5.5")
        #expect(entry.date == minutesAgo(10))
        let counts: [Int] = [entry.input, entry.output, entry.cacheRead, entry.cacheWrite]
        #expect(counts == [200, 50, 800, 0])
    }

    @Test func entriesSummarizeWithoutAPrice() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try F.write([F.codexTokenCount(at: minutesAgo(10), total: 1050)], to: rollout("17", "a"))
        var reader = CodexUsageReader(sessionsDirectory: root)
        let entries = reader.refreshEntries(now: F.now, calendar: F.utc)
        let summary = UsageSummary.make(entries: entries, hits: [], plan: nil, now: F.now,
            calendar: F.utc)
        #expect(summary.today.total == 1050)
        #expect(summary.today.byModel.map(\.model) == ["codex"])
        #expect(summary.today.estimatedCostUSD == nil)
        #expect(summary.today.unpricedTokens == 1050)
    }

    @Test func entriesAreIncrementalAndWaitForCompleteLines() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let file = rollout("17", "a")
        let second = F.codexTokenCount(at: minutesAgo(5), total: 2100)
        try F.write(
            [F.codexTokenCount(at: minutesAgo(10), total: 1050)],
            unterminated: String(second.prefix(40)),
            to: file
        )
        var reader = CodexUsageReader(sessionsDirectory: root)
        #expect(reader.refreshEntries(now: F.now, calendar: F.utc).count == 1)
        try F.append(String(second.dropFirst(40)) + "\n", to: file)
        #expect(reader.refreshEntries(now: F.now, calendar: F.utc).count == 2)
    }

    @Test func foldersOlderThanSevenDaysAreNotListed() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try F.write(
            [F.codexTokenCount(at: F.now, total: 1)],
            to: rollout("01", "old")
        )
        var reader = CodexUsageReader(sessionsDirectory: root)
        #expect(reader.refreshEntries(now: F.now, calendar: F.utc).isEmpty)
        #expect(reader.latestLimits(now: F.now, calendar: F.utc) == nil)
    }
}
