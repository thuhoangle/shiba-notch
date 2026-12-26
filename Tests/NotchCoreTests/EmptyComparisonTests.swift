import Foundation
import Testing

@testable import NotchCore

@Suite final class EmptyComparisonTests {
    let scratch: URL
    let url = URL(string: "http://localhost:8787/")!
    let at = Date(timeIntervalSince1970: 1_000_000)

    init() throws {
        scratch = try AgentFixtures.scratch("empty")
    }

    deinit {
        try? FileManager.default.removeItem(at: scratch)
    }

    /// A finished turn with the given statuses and changed share.
    func turn(
        before: Int?, after: Int?, changed: Double?, mimeTypes: (String?, String?) = (nil, nil)
    ) throws -> TurnCapture {
        var store = TurnCaptures(temporaryDirectory: scratch)
        let begun = store.begin(sessionId: "s", url: url, prompt: "p", at: at)
        let id = try #require(begun)
        func page(_ status: Int?, _ mimeType: String?) -> Result<PageCapture, CaptureFailure> {
            .success(PageCapture(
                png: Data("png".utf8), finalURL: url, statusCode: status, mimeType: mimeType,
                isComplete: true))
        }
        try store.record(
            page(before, mimeTypes.0), slot: .before, sessionId: "s", turn: id, at: at)
        _ = store.finish(sessionId: "s", at: at)
        try store.record(
            page(after, mimeTypes.1), slot: .after, sessionId: "s", turn: id, at: at)
        if let changed {
            let diff = PixelDiffResult(changedFraction: changed, heatmapPNG: Data("h".utf8))
            try store.recordDiff(.success(diff), sessionId: "s", turn: id)
        }
        return try #require(store.turns(for: "s").last)
    }

    @Test(arguments: [(200, 200), (404, 404), (500, 404), (404, 200)])
    func identicalBeforeAndAfterAreEmpty(before: Int, after: Int) throws {
        #expect(try turn(before: before, after: after, changed: 0).isEmptyComparison)
    }

    @Test(arguments: [0.0001, 0.02])
    func anyChangedPixelIsWorthShowing(changed: Double) throws {
        #expect(try !turn(before: 200, after: 200, changed: changed).isEmptyComparison)
    }

    @Test func pendingDiffIsShown() throws {
        #expect(try !turn(before: 200, after: 200, changed: nil).isEmptyComparison)
    }

    @Test func aMissingBeforeIsShownNextToItsAfter() throws {
        var store = TurnCaptures(temporaryDirectory: scratch)
        let begun = store.begin(
            sessionId: "s", url: url, prompt: "p", at: at, before: .failed("No server"))
        let id = try #require(begun)
        _ = store.finish(sessionId: "s", at: at)
        let page = PageCapture(
            png: Data("png".utf8), finalURL: url, statusCode: 200, isComplete: true)
        try store.record(.success(page), slot: .after, sessionId: "s", turn: id, at: at)
        #expect(try !#require(store.turns(for: "s").last).isEmptyComparison)
    }

    @Test(arguments: ["application/json", "text/plain", "Application/JSON"])
    func documentsThatAreNotHTMLAreEmptyEvenWhenTheyChange(mimeType: String) throws {
        let turn = try turn(
            before: 200, after: 200, changed: 0.004, mimeTypes: (mimeType, mimeType))
        #expect(turn.isEmptyComparison)
    }

    @Test func anHTMLSideKeepsTheTurn() throws {
        #expect(try !turn(
            before: 200, after: 200, changed: 0.01, mimeTypes: ("text/plain", "text/html"))
            .isEmptyComparison)
        #expect(try !turn(
            before: 200, after: 200, changed: 0.01,
            mimeTypes: ("application/xhtml+xml", "application/xhtml+xml")).isEmptyComparison)
    }

    @Test func agentProofIsNeverEmpty() {
        let file = StoredAgentFile(
            file: scratch.appendingPathComponent("a.png"), originalName: "a.png", kind: .png,
            byteCount: 1)
        let proof = TurnCapture.proof(
            before: file, after: file, title: nil, url: nil, receivedAt: at)
        #expect(!proof.isEmptyComparison)
    }
}
