import Foundation
import NotchCore
import os

extension AppModel {
    nonisolated private static let captureLog = Logger(
        subsystem: "dev.shiba.notch", category: "before-after")

    /// How long UserPromptSubmit may wait for its Before, from when the hook arrived. The hook
    /// script gives up after 1 s; Claude's turn starts once the hook answers.
    private static let beforeHold: TimeInterval = 0.8

    /// Captures run in `captureQueue`, one session's in hook order: one takes 0.4 to 5 s and the
    /// hook server answers a hook only after `handle` returns, which would hold Claude's turn.
    func trackCaptures(for event: HookEvent, now: Date) {
        let sessionId = event.sessionId
        switch event.hookEventName {
        case "UserPromptSubmit":
            let prompt = event.prompt
            let root = projectRoot(for: event.cwd)
            turnCaptures.promptSubmitted(sessionId: sessionId, at: now)
            beforeCaptures[sessionId] = captureQueue.enqueue(sessionId: sessionId) { ticket in
                await self.captureBefore(ticket, prompt: prompt, root: root, promptAt: now)
            }
        case "Stop":
            let root = projectRoot(for: event.cwd)
            // Read now: the next prompt's handler replaces it while this waits in the queue.
            let prompt = turnPrompts[sessionId]
            captureQueue.enqueue(sessionId: sessionId) { ticket in
                await self.captureAfter(ticket, prompt: prompt, root: root, stoppedAt: now)
            }
        case "PreToolUse":
            captureQueue.noteToolUse(sessionId: sessionId, toolName: event.toolName)
        case "SessionEnd":
            forgetCaptures(sessionIds: [sessionId])
        default:
            break
        }
    }

    /// Holds UserPromptSubmit until its Before is captured, within what is left of
    /// `beforeHold`, which usually keeps Claude's first edit out of it. A Before still running
    /// after that (behind another session's capture, say) is flagged if a file-writing tool
    /// starts before it finishes.
    func holdForBefore(of event: HookEvent, arrivedAt: Date) async {
        guard event.hookEventName == "UserPromptSubmit",
              let job = beforeCaptures.removeValue(forKey: event.sessionId)
        else { return }
        let left = Self.beforeHold - Date().timeIntervalSince(arrivedAt)
        guard left > 0 else { return }
        await captureQueue.wait(for: job, upTo: .seconds(left))
    }

    func forgetCaptures(sessionIds: some Sequence<String>) {
        for id in sessionIds {
            beforeCaptures[id] = nil
            captureQueue.sessionEnded(id)
            for proof in turnCaptures.proofs(for: id) { discardAgentImages(of: proof) }
            turnCaptures.sessionEnded(id)
        }
    }

    /// Page turns and agent proofs of the session's latest turn and before, oldest first.
    func captures(for sessionId: String) -> [TurnCapture] {
        turnCaptures.current(for: sessionId)
    }

    /// The Finished banner's thumbnails: only the pair of the turn that banner is about.
    func capturePair(for completion: Completion) -> TurnCapture? {
        turnCaptures.pair(for: completion.sessionId, stoppedAt: completion.finishedAt)
            .flatMap { $0.isEmptyComparison ? nil : $0 }
    }

    private func isLive(session sessionId: String) -> Bool {
        sessions.contains { $0.id == sessionId }
    }

    /// Adds the files to the session's message field as attachments, the same as a drop:
    /// images are read now and saved with the reply, so deleting the original later is safe.
    /// The field shows why a file was refused; the rejections are returned too.
    @discardableResult
    func attachToReply(_ files: [URL], sessionId: String) -> [AttachmentRejection] {
        let waiting = replyAttachments[sessionId]?.count ?? 0
        let rejections = addToReply(
            AttachmentIntake.attachments(
                forFiles: files, room: AttachmentIntake.maxAttachments - waiting),
            sessionId: sessionId)
        for rejection in rejections {
            let reason = rejection.localizedDescription
            Self.captureLog.error("Attach to reply refused a file: \(reason, privacy: .public)")
        }
        return rejections
    }

    @discardableResult
    func addToReply(
        _ incoming: [Result<ReplyAttachment, AttachmentRejection>], sessionId: String
    ) -> [AttachmentRejection] {
        // A drop can finish loading after the session ended and its drafts were cleared.
        guard isLive(session: sessionId) else { return [] }
        let waiting = replyAttachments[sessionId] ?? []
        let merged = AttachmentIntake.merge(incoming, into: waiting)
        replyAttachments[sessionId] = merged.attachments.isEmpty ? nil : merged.attachments
        replyNotices[sessionId] = AttachNotice.text(
            attached: merged.attachments.count - waiting.count,
            reasons: merged.rejections.map(\.localizedDescription))
        return merged.rejections
    }

    private func projectRoot(for cwd: String) -> String {
        gitContexts[cwd]?.worktreeRoot ?? cwd
    }

    /// A second prompt before Stop keeps the first Before, as the turn diff does. A prompt
    /// that arrived while the previous turn's After was still capturing reuses that After: it
    /// is the page at the time of the prompt, and a new capture would only start later.
    private func captureBefore(
        _ ticket: CaptureQueue.Ticket, prompt: String?, root: String, promptAt: Date
    ) async {
        let sessionId = ticket.sessionId
        guard isLive(session: sessionId), turnCaptures.openTurn(for: sessionId) == nil,
              let url = await resolveURL(sessionId: sessionId, prompt: prompt, root: root),
              isLive(session: sessionId),
              let turn = turnCaptures.begin(
                  sessionId: sessionId, url: url, prompt: prompt, at: promptAt)
        else { return }
        do {
            if try turnCaptures.reusePreviousAfter(
                sessionId: sessionId, turn: turn, capturedSince: promptAt) {
                return
            }
        } catch {
            Self.captureLog.error("Reusing the last After failed: \(error.localizedDescription)")
        }
        await capture(url, slot: .before, ticket: ticket, turn: turn)
    }

    /// A server started during the turn still gets an After, next to a Before that says why
    /// it is missing.
    private func captureAfter(
        _ ticket: CaptureQueue.Ticket, prompt: String?, root: String, stoppedAt: Date
    ) async {
        let sessionId = ticket.sessionId
        guard isLive(session: sessionId) else { return }
        if turnCaptures.openTurn(for: sessionId) == nil {
            guard let url = await resolveURL(sessionId: sessionId, prompt: nil, root: root),
                  isLive(session: sessionId),
                  turnCaptures.begin(
                      sessionId: sessionId, url: url, prompt: prompt, at: stoppedAt,
                      before: .failed("No server when the prompt was sent")) != nil
            else { return }
        }
        guard let turn = turnCaptures.finish(sessionId: sessionId, at: stoppedAt) else { return }
        guard let url = turn.url else { return }
        await capture(url, slot: .after, ticket: ticket, turn: turn.id)
        await diff(sessionId: sessionId, turn: turn.id)
    }

    private func resolveURL(sessionId: String, prompt: String?, root: String) async -> URL? {
        let listeners = await Task.detached { ListeningPorts().listeners() }.value
        return DevServerURL.choose(
            prompt: prompt, remembered: turnCaptures.lastURL(for: sessionId),
            usedPorts: turnCaptures.usedPorts(for: sessionId), listeners: listeners,
            projectRoot: root)
    }

    private func capture(
        _ url: URL, slot: CaptureSlot, ticket: CaptureQueue.Ticket, turn: UUID
    ) async {
        let sessionId = ticket.sessionId
        let result: Result<PageCapture, CaptureFailure>
        do {
            let page = try await snapshotter.capture(url)
            result = .success(PageCapture(
                png: page.png, finalURL: page.finalURL, statusCode: page.statusCode,
                mimeType: page.mimeType, isComplete: page.isComplete))
        } catch {
            result = .failure(CaptureFailure(error.message))
            Self.captureLog.error(
                "Capture of port \(url.port ?? 0) failed: \(error.message, privacy: .public)")
        }
        do {
            try turnCaptures.record(
                result, slot: slot, sessionId: sessionId, turn: turn, at: Date(),
                editedDuringCapture: captureQueue.editedSince(ticket))
        } catch {
            Self.captureLog.error("Saving a capture failed: \(error.localizedDescription)")
            try? turnCaptures.record(
                .failure(CaptureFailure("Could not save the capture")), slot: slot,
                sessionId: sessionId, turn: turn, at: Date())
        }
    }

    func diff(sessionId: String, turn id: UUID) async {
        guard let turn = turnCaptures.timeline(for: sessionId).first(where: { $0.id == id }),
              let before = turn.before.shot?.file, let after = turn.after?.shot?.file
        else { return }
        let differ = pixelDiff
        let result = await Task.detached { () -> Result<PixelDiffResult, PixelDiffError> in
            guard let old = try? Data(contentsOf: before), let new = try? Data(contentsOf: after)
            else { return .failure(.unreadableImage) }
            do throws(PixelDiffError) {
                return .success(try differ.compare(before: old, after: new))
            } catch {
                return .failure(error)
            }
        }.value
        do {
            try turnCaptures.recordDiff(result, sessionId: sessionId, turn: id)
        } catch {
            Self.captureLog.error(
                "Saving the changes overlay failed: \(error.localizedDescription)")
        }
    }
}
