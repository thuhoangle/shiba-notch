import Foundation

/// One page capture as saved: the PNG file and what the viewer's header names.
public struct CapturedShot: Sendable, Equatable {
    public let file: URL
    /// The URL after redirects, so a login redirect shows why the page looks wrong. nil for an
    /// agent's screenshot sent without `--url`.
    public let finalURL: URL?
    public let statusCode: Int?
    /// The main document's MIME type, lowercased. nil when unknown, as for an agent's proof.
    public let mimeType: String?
    /// False when the page was still loading or changing at the time cap.
    public let isComplete: Bool
    public let at: Date
    /// A file-writing tool started after the hook that asked for this capture and before it
    /// finished, so the page may already show that tool's change.
    public let editedDuringCapture: Bool
}

public enum ShotState: Sendable, Equatable {
    case capturing
    case captured(CapturedShot)
    case failed(String)
    /// An agent's After-only proof.
    case notSent

    public var shot: CapturedShot? {
        if case let .captured(shot) = self { return shot }
        return nil
    }
}

/// What a fresh capture hands the store; the store owns where its PNG goes.
public struct PageCapture: Sendable {
    public let png: Data
    public let finalURL: URL
    public let statusCode: Int?
    public let mimeType: String?
    public let isComplete: Bool

    public init(
        png: Data, finalURL: URL, statusCode: Int?, mimeType: String? = nil, isComplete: Bool
    ) {
        self.png = png
        self.finalURL = finalURL
        self.statusCode = statusCode
        self.mimeType = mimeType?.lowercased()
        self.isComplete = isComplete
    }
}

public struct CaptureDiff: Sendable, Equatable {
    public let changedFraction: Double
    public let heatmap: URL

    public var label: String { PixelDiff.label(changedFraction) }
}

/// Where a capture's images came from.
public enum CaptureSource: Sendable, Equatable {
    /// The app captured the session's local page at the prompt and at Stop.
    case page
    /// The agent sent its own screenshots with `shiba proof`.
    case agent(title: String?)

    public var isAgent: Bool { self != .page }
}

/// A turn's Before and After of the session's local page, or an agent's proof.
public struct TurnCapture: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let source: CaptureSource
    /// nil only for an agent proof sent without a URL.
    public let url: URL?
    public let prompt: String?
    public let startedAt: Date
    /// The Stop that closed the turn, as the completion banner records it.
    public internal(set) var stoppedAt: Date?
    public internal(set) var before: ShotState
    /// nil while the turn runs.
    public internal(set) var after: ShotState?
    public internal(set) var diff: CaptureDiff?
    public internal(set) var diffError: String?

    public var isOpen: Bool { after == nil }
    public var hasPair: Bool { before.shot != nil && after?.shot != nil }

    /// A page turn with nothing to look at, which the viewer and the Finished banner leave out:
    /// every shot so far is a document that is not HTML (Metro's manifest JSON, an API's
    /// text), or Before and After are identical, as a turn that never touched the UI gives.
    /// An unknown MIME type counts as a page. Agent proofs are always shown.
    public var isEmptyComparison: Bool {
        guard source == .page else { return false }
        let shots = [before.shot, after?.shot].compactMap(\.self)
        if !shots.isEmpty, !shots.contains(where: { Self.isPageType($0.mimeType) }) {
            return true
        }
        return hasPair && diff?.changedFraction == 0
    }

    private static func isPageType(_ mimeType: String?) -> Bool {
        mimeType.map { ["text/html", "application/xhtml+xml"].contains($0) } ?? true
    }

    /// A closed turn from an agent's screenshots, which are already in the agent file store.
    /// An After-only proof has no Before rather than a failed one.
    public static func proof(
        before: StoredAgentFile?, after: StoredAgentFile, title: String?, url: URL?,
        receivedAt: Date
    ) -> TurnCapture {
        func shot(_ file: StoredAgentFile) -> ShotState {
            .captured(CapturedShot(
                file: file.file, finalURL: url, statusCode: nil, mimeType: nil, isComplete: true,
                at: receivedAt, editedDuringCapture: false))
        }
        return TurnCapture(
            id: UUID(), source: .agent(title: title), url: url, prompt: nil,
            startedAt: receivedAt, stoppedAt: receivedAt,
            before: before.map(shot) ?? .notSent, after: shot(after))
    }
}

public enum CaptureSlot: Sendable {
    case before
    case after
}

/// Per-session Before/After captures, newest last, as PNGs in a private temporary folder.
///
/// A session keeps its last `maxTurns` turns; older ones and everything on SessionEnd are
/// deleted from disk. The folder is 0700 and is wiped at launch, since nothing refers to files
/// left by an earlier run. Session ids never reach a path: each session gets a random folder.
///
/// Agent proofs sit in a list of their own, so the page turns keep their order-based rules
/// (the open turn is the last one). Their images belong to `AgentFileStore`, which the caller
/// cleans up; only their Changes overlays are written here.
public struct TurnCaptures {
    public static let maxTurns = 10

    public let root: URL
    private var turns: [String: [TurnCapture]] = [:]
    private var proofs: [String: [TurnCapture]] = [:]
    private var folders: [String: URL] = [:]
    /// Survives a turn without a capture so a later turn compares the same page.
    private var lastURLs: [String: URL] = [:]
    /// Every port a turn of the session captured, which a URL in a later prompt may name.
    private var usedPorts: [String: Set<Int>] = [:]
    private var lastPrompts: [String: Date] = [:]

    public init(temporaryDirectory: URL = FileManager.default.temporaryDirectory) {
        root = temporaryDirectory.appendingPathComponent("shiba-notch-captures")
    }

    /// Deletes an earlier run's files. Only for the copy that owns the hook socket, since a
    /// debug run shares the folder with the installed app.
    public func removeLeftovers() {
        LeftoverFolder.discard(root)
    }

    public func turns(for sessionId: String) -> [TurnCapture] {
        turns[sessionId] ?? []
    }

    public func proofs(for sessionId: String) -> [TurnCapture] {
        proofs[sessionId] ?? []
    }

    /// Page turns and agent proofs, oldest first, each by when it started. A proof sent during
    /// a turn therefore sorts after that turn and stays newest when the turn's After lands.
    public func timeline(for sessionId: String) -> [TurnCapture] {
        (turns(for: sessionId) + proofs(for: sessionId)).sorted {
            ($0.startedAt, $0.source.isAgent ? 1 : 0) < ($1.startedAt, $1.source.isAgent ? 1 : 0)
        }
    }

    /// Records the session's latest prompt, so `current(for:)` can tell its turn has no capture.
    public mutating func promptSubmitted(sessionId: String, at: Date) {
        lastPrompts[sessionId] = at
    }

    /// What the viewer shows: the timeline without empty comparisons, or nothing when its newest
    /// capture closed before the latest prompt. A turn that captured nothing then shows no
    /// image rather than an earlier turn's, which would read as this turn's result. The close
    /// time, not the start, decides: a second prompt during a turn belongs to that turn.
    public func current(for sessionId: String) -> [TurnCapture] {
        let shown = timeline(for: sessionId).filter { !$0.isEmptyComparison }
        guard let newest = shown.last, let prompt = lastPrompts[sessionId],
              let closed = newest.stoppedAt, closed < prompt
        else { return shown }
        return []
    }

    /// Adds an agent proof; returns the proof dropped to stay within `maxTurns`, whose images
    /// the caller removes.
    public mutating func addProof(_ proof: TurnCapture, sessionId: String) -> TurnCapture? {
        var list = proofs[sessionId] ?? []
        list.append(proof)
        let dropped = list.count > Self.maxTurns ? list.removeFirst() : nil
        if let heatmap = dropped?.diff?.heatmap { try? FileManager.default.removeItem(at: heatmap) }
        proofs[sessionId] = list
        return dropped
    }

    public func lastURL(for sessionId: String) -> URL? {
        lastURLs[sessionId]
    }

    public func usedPorts(for sessionId: String) -> Set<Int> {
        usedPorts[sessionId] ?? []
    }

    public func openTurn(for sessionId: String) -> TurnCapture? {
        turns[sessionId]?.last.flatMap { $0.isOpen ? $0 : nil }
    }

    /// Starts a turn with its Before capturing. nil while the session's turn is still open: a
    /// second prompt before Stop keeps the first Before, as the turn diff does.
    public mutating func begin(
        sessionId: String, url: URL, prompt: String?, at: Date, before: ShotState = .capturing
    ) -> UUID? {
        guard openTurn(for: sessionId) == nil else { return nil }
        let turn = TurnCapture(
            id: UUID(), source: .page, url: url, prompt: prompt, startedAt: at, before: before)
        lastURLs[sessionId] = url
        if let port = url.port { usedPorts[sessionId, default: []].insert(port) }
        var list = turns[sessionId] ?? []
        list.append(turn)
        while list.count > Self.maxTurns {
            removeFiles(of: list.removeFirst())
        }
        turns[sessionId] = list
        return turn.id
    }

    /// The pair captured for the turn that stopped at `stoppedAt`. nil when that turn has no
    /// pair, even if an earlier turn does: a banner must not show another turn's page.
    public func pair(for sessionId: String, stoppedAt: Date) -> TurnCapture? {
        turns[sessionId]?.last { $0.stoppedAt == stoppedAt && $0.hasPair }
    }

    /// Marks the open turn's After as capturing and returns it; nil when no turn is open.
    public mutating func finish(sessionId: String, at: Date) -> TurnCapture? {
        guard let turn = openTurn(for: sessionId) else { return nil }
        update(sessionId: sessionId, turn: turn.id) {
            $0.after = .capturing
            $0.stoppedAt = at
        }
        return storedTurn(sessionId: sessionId, id: turn.id)
    }

    /// Saves the PNG and records the shot. A turn dropped meanwhile (SessionEnd, cap) is
    /// ignored and nothing is written.
    public mutating func record(
        _ result: Result<PageCapture, CaptureFailure>, slot: CaptureSlot,
        sessionId: String, turn id: UUID, at: Date, editedDuringCapture: Bool = false
    ) throws {
        guard storedTurn(sessionId: sessionId, id: id) != nil else { return }
        let state: ShotState
        switch result {
        case let .failure(failure):
            state = .failed(failure.message)
        case let .success(page):
            let file = try write(page.png, name: "\(id.uuidString)-\(slot).png", for: sessionId)
            state = .captured(CapturedShot(
                file: file, finalURL: page.finalURL, statusCode: page.statusCode,
                mimeType: page.mimeType, isComplete: page.isComplete, at: at, editedDuringCapture: editedDuringCapture))
        }
        update(sessionId: sessionId, turn: id) { turn in
            switch slot {
            case .before: turn.before = state
            case .after: turn.after = state
            }
        }
    }

    /// Gives the turn the previous turn's After as its Before when that After finished at or
    /// after `capturedSince` (the prompt), for the same URL. The file is copied, so pruning one
    /// turn never deletes the other's image. Returns false and leaves the turn alone otherwise.
    public mutating func reusePreviousAfter(
        sessionId: String, turn id: UUID, capturedSince: Date
    ) throws -> Bool {
        guard let list = turns[sessionId],
              let index = list.firstIndex(where: { $0.id == id }), index > 0,
              let previous = list[index - 1].after?.shot, previous.at >= capturedSince,
              list[index - 1].url == list[index].url
        else { return false }
        let name = "\(id.uuidString)-before.png"
        let file = try folder(for: sessionId).appendingPathComponent(name)
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.copyItem(at: previous.file, to: file)
        let shot = CapturedShot(
            file: file, finalURL: previous.finalURL, statusCode: previous.statusCode,
            mimeType: previous.mimeType, isComplete: previous.isComplete, at: previous.at,
            editedDuringCapture: previous.editedDuringCapture)
        update(sessionId: sessionId, turn: id) { $0.before = .captured(shot) }
        return true
    }

    public mutating func recordDiff(
        _ result: Result<PixelDiffResult, PixelDiffError>, sessionId: String, turn id: UUID
    ) throws {
        guard storedTurn(sessionId: sessionId, id: id) != nil else { return }
        switch result {
        case let .success(diff):
            let file = try write(
                diff.heatmapPNG, name: "\(id.uuidString)-changes.png", for: sessionId)
            update(sessionId: sessionId, turn: id) {
                $0.diff = CaptureDiff(changedFraction: diff.changedFraction, heatmap: file)
            }
        case let .failure(error):
            update(sessionId: sessionId, turn: id) { $0.diffError = error.localizedDescription }
        }
    }

    public mutating func sessionEnded(_ sessionId: String) {
        turns[sessionId] = nil
        proofs[sessionId] = nil
        lastURLs[sessionId] = nil
        usedPorts[sessionId] = nil
        lastPrompts[sessionId] = nil
        if let folder = folders.removeValue(forKey: sessionId) {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// For sessions dropped without a SessionEnd.
    public mutating func retain(sessionIds: Set<String>) {
        let known = Set(turns.keys).union(folders.keys).union(lastURLs.keys)
            .union(usedPorts.keys).union(proofs.keys).union(lastPrompts.keys)
        for id in known.subtracting(sessionIds) {
            sessionEnded(id)
        }
    }

    private func storedTurn(sessionId: String, id: UUID) -> TurnCapture? {
        turns[sessionId]?.first { $0.id == id } ?? proofs[sessionId]?.first { $0.id == id }
    }

    private mutating func update(
        sessionId: String, turn id: UUID, _ change: (inout TurnCapture) -> Void
    ) {
        if var list = turns[sessionId], let index = list.firstIndex(where: { $0.id == id }) {
            change(&list[index])
            turns[sessionId] = list
        } else if var list = proofs[sessionId],
                  let index = list.firstIndex(where: { $0.id == id }) {
            change(&list[index])
            proofs[sessionId] = list
        }
    }

    private mutating func write(_ data: Data, name: String, for sessionId: String) throws -> URL {
        let folder = try folder(for: sessionId)
        let file = folder.appendingPathComponent(name)
        try data.write(to: file, options: .atomic)
        return file
    }

    private mutating func folder(for sessionId: String) throws -> URL {
        if let folder = folders[sessionId] { return folder }
        let manager = FileManager.default
        try manager.createDirectory(
            at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // createDirectory applies the mode only to directories it creates.
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        let folder = root.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(
            at: folder, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        folders[sessionId] = folder
        return folder
    }

    private func removeFiles(of turn: TurnCapture) {
        let files = [turn.before.shot?.file, turn.after?.shot?.file, turn.diff?.heatmap]
        for case let file? in files {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

/// Why a capture produced no image, in words the viewer shows as they are.
public struct CaptureFailure: Error, Sendable, Equatable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }
}
