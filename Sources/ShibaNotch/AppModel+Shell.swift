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

    var workingCount: Int {
        sessions.count { $0.phase == .working }
    }

    var isAnyoneWaiting: Bool {
        !approvals.isEmpty
            || sessions.contains { $0.phase == .waitingForApproval || $0.phase == .needsInput }
    }

    var showsHotKeyHint: Bool {
        hotKeyError == nil && hotKeyUses < Self.hotKeyHintUses
    }

    var visibleTabs: [PanelTab] { PanelTab.visible(features) }

    /// Saved at once. A tab turned off while it is open leaves the panel on Sessions.
    func setFeature(_ feature: NotchFeature, on: Bool) {
        features.set(feature, on: on)
        UserDefaults.standard.set(features.stored, forKey: FeatureVisibility.defaultsKey)
        if !visibleTabs.contains(panelTab) {
            selectedChatID = nil
            panelTab = .sessions
        }
        if feature == .snapZones { onSnapZonesChanged?(on) }
    }

    var tabCounts: [PanelTab: TabCount] {
        let items = inboxItems
        let blocking = items.filter(\.isBlocking).count
        return [
            .inbox: TabCount(value: blocking > 0 ? blocking : items.count, isUrgent: blocking > 0),
            .sessions: TabCount(value: sessions.count),
            .prs: TabCount(value: prs.filter(\.needsMyAction).count),
            .shelf: TabCount(value: shelves.fileCount),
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
        clearExpiredShelves()
        if !approvals.isEmpty { panelTab = .inbox }
        if !visibleTabs.contains(panelTab) { panelTab = .sessions }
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

    func clearInbox() {
        for item in inboxItems {
            switch item {
            case .approval: break
            case let .completion(completion): dismissInboxCompletion(sessionId: completion.sessionId)
            case let .failingCI(pr): dismissFailingCI(pr)
            case let .agentFiles(card): closeFilesCard(id: card.id)
            }
        }
    }

    func markFailingCISeen() {
        var seen = seenFailingCI
        InboxFeed.failingCI(in: prs, hiddenBy: ciDismissals).forEach { seen.dismiss($0) }
        seenFailingCI = seen
    }

    func openPullRequest(_ pr: PullRequest) {
        NSWorkspace.shared.open(pr.url)
    }
}
