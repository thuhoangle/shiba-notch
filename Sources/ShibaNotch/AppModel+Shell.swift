import AppKit
import NotchCore
import SwiftUI

extension AppModel {
    private static let hotKeyHintUses = 3

    var inboxItems: [InboxItem] {
        InboxFeed.items(
            approvals: approvals, completions: inboxCompletions.entries, prs: prs,
            files: agentFileCards.entries, ciDismissals: ciDismissals)
    }

    var headerSummaryParts: [String] {
        HeaderSummary.parts(sessions: sessions, approvals: approvals)
    }

    var isAnyoneWaiting: Bool {
        !approvals.isEmpty
            || sessions.contains { $0.phase == .waitingForApproval || $0.phase == .needsInput }
    }

    var showsHotKeyHint: Bool {
        hotKeyError == nil && hotKeyUses < Self.hotKeyHintUses
    }

    var tabCounts: [PanelTab: TabCount] {
        let items = inboxItems
        let blocking = items.filter(\.isBlocking).count
        return [
            .inbox: TabCount(value: blocking > 0 ? blocking : items.count, isUrgent: blocking > 0),
            .sessions: TabCount(value: sessions.count),
            .prs: TabCount(value: prs.filter(\.needsMyAction).count),
            .shelf: TabCount(value: shelf.items.count),
        ]
    }

    /// Red while the Simulator tab records, green while any simulator runs.
    var tabDots: [PanelTab: TabDot] {
        if simulator.isRecording {
            return [.device: TabDot(color: Theme.statusDanger, meaning: "Recording")]
        }
        guard simulator.hasBootedDevice else { return [:] }
        return [.device: TabDot(color: Theme.statusSuccess, meaning: "A simulator is running")]
    }

    /// Only sessions mid tool call get a tag; the log's last entry names the tool.
    var toolTags: [String: String] {
        var tags: [String: String] = [:]
        for session in sessions where session.activity != nil {
            if let tool = activityLog.recent(for: session.id).last?.tool { tags[session.id] = tool }
        }
        return tags
    }

    var selectedSession: AgentSession? {
        guard let selectedAgentID else { return nil }
        return sessions.first { $0.id == selectedAgentID }
    }

    /// Opening while something waits lands on Inbox; otherwise the last tab stays. A pushed
    /// agent detail does not survive a collapse; an open chat does, so a question asked
    /// before collapsing shows its answer on the next open.
    func panelWillExpand() {
        selectedAgentID = nil
        clearFreedWorktrees()
        if !approvals.isEmpty { panelTab = .inbox }
        if !panelTab.isShipped { panelTab = .sessions }
        if panelTab != .device, simulator.wasOpened {
            Task { await simulator.refreshDevices() }
        }
    }

    func dismissInboxCompletion(sessionId: String) {
        inboxCompletions.remove(sessionId: sessionId)
    }

    func dismissFailingCI(_ pr: PullRequest) {
        ciDismissals.dismiss(pr)
    }

    func openPullRequest(_ pr: PullRequest) {
        NSWorkspace.shared.open(pr.url)
    }
}
