import Foundation
import Testing

@testable import NotchCore

@Suite struct TurnCapturesTests {
    let temp: URL
    let url = URL(string: "http://localhost:5173/")!
    let at = Date(timeIntervalSince1970: 1_000_000)
    let png = Data("png".utf8)

    init() throws {
        temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("captures-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    }

    func page(_ data: Data? = nil) -> Result<PageCapture, CaptureFailure> {
        .success(PageCapture(png: data ?? png, finalURL: url, statusCode: 200, isComplete: true))
    }

    func fullTurn(_ store: inout TurnCaptures, session: String = "s1") throws -> UUID {
        let started = store.begin(sessionId: session, url: url, prompt: "p", at: at)
        let id = try #require(started)
        try store.record(page(), slot: .before, sessionId: session, turn: id, at: at)
        _ = store.finish(sessionId: session, at: at)
        try store.record(page(), slot: .after, sessionId: session, turn: id, at: at)
        return id
    }

    @Test func aLaterPromptWithNoCaptureHidesTheEarlierTurn() throws {
        var store = TurnCaptures(temporaryDirectory: temp)
        store.promptSubmitted(sessionId: "s1", at: at)
        _ = try fullTurn(&store)
        #expect(store.current(for: "s1").count == 1)
        store.promptSubmitted(sessionId: "s1", at: at.addingTimeInterval(60))
        #expect(store.current(for: "s1").isEmpty)
        #expect(store.timeline(for: "s1").count == 1)
    }

    @Test func anOpenTurnStaysCurrentThroughASecondPrompt() throws {
        var store = TurnCaptures(temporaryDirectory: temp)
        store.promptSubmitted(sessionId: "s1", at: at)
        let begun = store.begin(sessionId: "s1", url: url, prompt: "p", at: at)
        let id = try #require(begun)
        try store.record(page(), slot: .before, sessionId: "s1", turn: id, at: at)
        store.promptSubmitted(sessionId: "s1", at: at.addingTimeInterval(5))
        #expect(store.current(for: "s1").map(\.id) == [id])
        _ = store.finish(sessionId: "s1", at: at.addingTimeInterval(10))
        try store.record(page(), slot: .after, sessionId: "s1", turn: id, at: at)
        #expect(store.current(for: "s1").map(\.id) == [id])
    }

    @Test func aProofSentAfterThePromptIsCurrent() throws {
        var store = TurnCaptures(temporaryDirectory: temp)
        _ = try fullTurn(&store)
        store.promptSubmitted(sessionId: "s1", at: at.addingTimeInterval(60))
        let file = StoredAgentFile(
            file: temp.appendingPathComponent("a.png"), originalName: "a.png", kind: .png,
            byteCount: 1)
        let proof = TurnCapture.proof(
            before: nil, after: file, title: nil, url: nil,
            receivedAt: at.addingTimeInterval(90))
        _ = store.addProof(proof, sessionId: "s1")
        #expect(store.current(for: "s1").count == 2)
    }

    @Test func turnGoesFromBeforeToAfterAndWritesPrivateFiles() throws {
        var store = TurnCaptures(temporaryDirectory: temp)
        let id = try fullTurn(&store)
        let turn = try #require(store.turns(for: "s1").last)
        #expect(turn.id == id)
        #expect(turn.hasPair)
        #expect(!turn.isOpen)
        let before = try #require(turn.before.shot?.file)
        #expect(try Data(contentsOf: before) == png)
        let mode = try FileManager.default.attributesOfItem(atPath: store.root.path)[
            .posixPermissions] as? Int
        #expect(mode == 0o700)
        #expect(before.path.contains("s1") == false)
    }

    @Test func secondPromptBeforeStopKeepsTheFirstBefore() throws {
        var store = TurnCaptures(temporaryDirectory: temp)
        let first = store.begin(sessionId: "s1", url: url, prompt: "one", at: at)
        let second = store.begin(sessionId: "s1", url: url, prompt: "two", at: at)
        #expect(first != nil)
        #expect(second == nil)
        #expect(store.turns(for: "s1").map(\.prompt) == ["one"])
    }

    @Test func stopWithoutPromptFinishesNothing() {
        var store = TurnCaptures(temporaryDirectory: temp)
        #expect(store.finish(sessionId: "s1", at: at) == nil)
    }

    @Test func bannerPairBelongsOnlyToItsOwnStop() throws {
        var store = TurnCaptures(temporaryDirectory: temp)
        _ = try fullTurn(&store)
        #expect(store.pair(for: "s1", stoppedAt: at) != nil)
        // The server stopped: the next turn captured nothing, so its banner shows no pair.
        #expect(store.pair(for: "s1", stoppedAt: at.addingTimeInterval(60)) == nil)
    }

    @Test func failuresAreKeptAsMessages() throws {
        var store = TurnCaptures(temporaryDirectory: temp)
        let started = store.begin(sessionId: "s1", url: url, prompt: nil, at: at)
        let id = try #require(started)
        try store.record(
            .failure(CaptureFailure("Server not running")), slot: .before,
            sessionId: "s1", turn: id, at: at)
        #expect(store.turns(for: "s1").last?.before == .failed("Server not running"))
        #expect(store.turns(for: "s1").last?.hasPair == false)
    }

    @Test func afterOnlyTurnStartsWithAFailedBefore() throws {
        var store = TurnCaptures(temporaryDirectory: temp)
        let id = store.begin(
            sessionId: "s1", url: url, prompt: nil, at: at,
            before: .failed("No server at the prompt"))
        #expect(id != nil)
        #expect(store.finish(sessionId: "s1", at: at)?.after == .capturing)
    }

    @Test func diffIsSavedNextToTheShots() throws {
        var store = TurnCaptures(temporaryDirectory: temp)
        let id = try fullTurn(&store)
        let diff = PixelDiffResult(changedFraction: 0.03, heatmapPNG: Data("heat".utf8))
        try store.recordDiff(.success(diff), sessionId: "s1", turn: id)
        let saved = try #require(store.turns(for: "s1").last?.diff)
        #expect(saved.label == "+3% changed")
        #expect(try Data(contentsOf: saved.heatmap) == Data("heat".utf8))
    }

    @Test func sessionEndDeletesItsFilesAndForgetsIt() throws {
        var store = TurnCaptures(temporaryDirectory: temp)
        _ = try fullTurn(&store)
        _ = try fullTurn(&store, session: "s2")
        let file = try #require(store.turns(for: "s1").last?.before.shot?.file)
        store.sessionEnded("s1")
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(store.turns(for: "s1").isEmpty)
        #expect(store.lastURL(for: "s1") == nil)
        #expect(store.turns(for: "s2").count == 1)
    }

    @Test func lateCaptureAfterSessionEndWritesNothing() throws {
        var store = TurnCaptures(temporaryDirectory: temp)
        let started = store.begin(sessionId: "s1", url: url, prompt: nil, at: at)
        let id = try #require(started)
        store.sessionEnded("s1")
        try store.record(page(), slot: .before, sessionId: "s1", turn: id, at: at)
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: store.root.path))
        #expect(leftovers?.isEmpty ?? true)
    }

    @Test func retainDropsSessionsThatWentAway() throws {
        var store = TurnCaptures(temporaryDirectory: temp)
        _ = try fullTurn(&store)
        _ = try fullTurn(&store, session: "s2")
        store.retain(sessionIds: ["s2"])
        #expect(store.turns(for: "s1").isEmpty)
        #expect(store.turns(for: "s2").count == 1)
    }

    @Test func oldTurnsBeyondTheCapAreDeleted() throws {
        var store = TurnCaptures(temporaryDirectory: temp)
        _ = try fullTurn(&store)
        let oldest = try #require(store.turns(for: "s1").first?.before.shot?.file)
        for _ in 0..<TurnCaptures.maxTurns {
            _ = try fullTurn(&store)
        }
        #expect(store.turns(for: "s1").count == TurnCaptures.maxTurns)
        #expect(!FileManager.default.fileExists(atPath: oldest.path))
    }

    @Test func onlyRemoveLeftoversWipesFilesFromAnEarlierRun() throws {
        var first = TurnCaptures(temporaryDirectory: temp)
        _ = try fullTurn(&first)
        let second = TurnCaptures(temporaryDirectory: temp)
        #expect(FileManager.default.fileExists(atPath: first.root.path))
        second.removeLeftovers()
        #expect(!FileManager.default.fileExists(atPath: first.root.path))
    }

    @Test func promptWhileTheLastAfterRanReusesItAsACopy() throws {
        var store = TurnCaptures(temporaryDirectory: temp)
        let prompt = at.addingTimeInterval(10)
        let firstStarted = store.begin(sessionId: "s1", url: url, prompt: "one", at: at)
        let first = try #require(firstStarted)
        try store.record(page(), slot: .before, sessionId: "s1", turn: first, at: at)
        _ = store.finish(sessionId: "s1", at: at)
        try store.record(
            page(Data("after".utf8)), slot: .after, sessionId: "s1", turn: first,
            at: prompt.addingTimeInterval(1), editedDuringCapture: true)
        let secondStarted = store.begin(sessionId: "s1", url: url, prompt: "two", at: prompt)
        let second = try #require(secondStarted)

        let didReuse = try store.reusePreviousAfter(
            sessionId: "s1", turn: second, capturedSince: prompt)
        #expect(didReuse)

        let turns = store.turns(for: "s1")
        let reused = try #require(turns.last?.before.shot)
        let after = try #require(turns.first?.after?.shot)
        #expect(reused.file != after.file)
        #expect(try Data(contentsOf: reused.file) == Data("after".utf8))
        #expect(reused.at == after.at)
        #expect(reused.editedDuringCapture)
        try FileManager.default.removeItem(at: after.file)
        #expect(FileManager.default.fileExists(atPath: reused.file.path))
    }

    @Test func anAfterFinishedBeforeThePromptIsNotReused() throws {
        var store = TurnCaptures(temporaryDirectory: temp)
        _ = try fullTurn(&store)
        let prompt = at.addingTimeInterval(1)
        let secondStarted = store.begin(sessionId: "s1", url: url, prompt: "two", at: prompt)
        let second = try #require(secondStarted)
        let didReuse = try store.reusePreviousAfter(
            sessionId: "s1", turn: second, capturedSince: prompt)
        #expect(!didReuse)
        #expect(store.turns(for: "s1").last?.before == .capturing)
    }

    @Test func anAfterOfAnotherURLOrAFailedOneIsNotReused() throws {
        var store = TurnCaptures(temporaryDirectory: temp)
        _ = try fullTurn(&store)
        let other = try #require(URL(string: "http://localhost:3000/"))
        let secondStarted = store.begin(sessionId: "s1", url: other, prompt: nil, at: at)
        let second = try #require(secondStarted)
        let reusedOtherURL = try store.reusePreviousAfter(
            sessionId: "s1", turn: second, capturedSince: at)
        #expect(!reusedOtherURL)

        _ = store.finish(sessionId: "s1", at: at)
        try store.record(
            .failure(CaptureFailure("Server not running")), slot: .after, sessionId: "s1",
            turn: second, at: at)
        let thirdStarted = store.begin(sessionId: "s1", url: other, prompt: nil, at: at)
        let third = try #require(thirdStarted)
        let reusedFailure = try store.reusePreviousAfter(
            sessionId: "s1", turn: third, capturedSince: at)
        #expect(!reusedFailure)
    }

    @Test func usedPortsCollectEveryTurnAndClearOnSessionEnd() throws {
        var store = TurnCaptures(temporaryDirectory: temp)
        _ = try fullTurn(&store)
        let other = try #require(URL(string: "http://localhost:3000/"))
        _ = store.begin(sessionId: "s1", url: other, prompt: nil, at: at)
        #expect(store.usedPorts(for: "s1") == [5173, 3000])
        store.sessionEnded("s1")
        #expect(store.usedPorts(for: "s1").isEmpty)
        _ = store.begin(sessionId: "s2", url: other, prompt: nil, at: at)
        store.retain(sessionIds: [])
        #expect(store.usedPorts(for: "s2").isEmpty)
    }
}
