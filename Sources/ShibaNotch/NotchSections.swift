import AppKit
import NotchCore
import SwiftUI

/// The header, then one scrolling page: a tab, or the agent detail pushed over the Sessions tab.
/// The panel reports its content height so the shape can hug it; a detail view may grow past
/// the tab height up to `detailMaxHeight`.
struct ExpandedNotchView: View {
    let model: AppModel
    let notchHeight: CGFloat
    let notchWidth: CGFloat
    let tabMaxHeight: CGFloat
    let detailMaxHeight: CGFloat
    let onHeightChange: (CGFloat) -> Void
    let onCollapse: () -> Void

    @State private var contentHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0
    @State private var belowHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let fadeHeight: CGFloat = 24
    private static let horizontalInset: CGFloat = 12

    private var detail: AgentSession? {
        model.panelTab == .sessions ? model.selectedSession : nil
    }

    private var chatThread: Chat? {
        guard model.panelTab == .chat, let id = model.selectedChatID else { return nil }
        return model.chat.chat(id)
    }

    /// A window or file drag over the notch takes the page; the tab comes back after it.
    private var isDropPage: Bool {
        model.snapDrag != nil || model.fileDrop != nil || showsFileActionResult
    }

    private var showsFileActionResult: Bool {
        model.showsFileActionPage && model.fileActionStatus != nil
    }

    private var isPushed: Bool { detail != nil || chatThread != nil || isDropPage }

    private var pageKey: String {
        if model.snapDrag != nil { return "snap" }
        if model.fileDrop != nil { return "drop" }
        if showsFileActionResult { return "drop-result" }
        if let detail { return "agent-\(detail.id)" }
        if let chatThread { return "chat-\(chatThread.id)" }
        return "tabs"
    }

    /// The scroll area's height; a pinned footer takes its share of the cap first. What opens
    /// below the footer grows the panel past the tab cap: taken from the list, its height would
    /// lift the footer, moving Limits off the pointer that clicked it and Cancel under one that
    /// has just clicked Zip.
    private var visibleHeight: CGFloat {
        let cap = isPushed || model.panelTab == .device
            ? detailMaxHeight : min(detailMaxHeight, tabMaxHeight + belowHeight)
        return max(0, min(contentHeight, cap - notchHeight - footerHeight - belowHeight))
    }

    private var overflows: Bool { contentHeight > visibleHeight + 0.5 }

    private var panelHeight: CGFloat { notchHeight + visibleHeight + footerHeight + belowHeight }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HeaderBand(model: model, notchWidth: notchWidth, height: notchHeight)
            ZStack(alignment: .top) {
                page
                    .id(pageKey)
                    .transition(pageTransition)
            }
            .animation(pageAnimation, value: pageKey)
            footer
            belowFooter
        }
        .frame(height: panelHeight, alignment: .top)
        // Files dropped anywhere on the panel go on the shelf. Fields that take attachments
        // (chat, replies) have their own drop targets, which win over this one.
        .onDrop(of: [.fileURL], delegate: ShelfDropDelegate(model: model, target: .active))
        .panelHintHost()
        .onChange(of: panelHeight) { _, height in
            // State starts at 0 on every expand; reporting before measuring would aim the
            // shape at the bare notch height mid-expand.
            if contentHeight > 0 { onHeightChange(height) }
        }
        .onExitCommand {
            if model.fileDrop != nil {
                model.cancelFileDrop()
            } else if detail != nil {
                model.selectedAgentID = nil
            } else if chatThread != nil {
                model.selectedChatID = nil
            } else {
                onCollapse()
            }
        }
    }

    private var page: some View {
        // The page fading out still observes the model: starting a chat adds a row to the list
        // it shows, and its new height must not land on the thread that replaced it.
        let key = pageKey
        return ScrollView {
            Group {
                if let drag = model.snapDrag {
                    SnapZonesView(model: model, drag: drag)
                } else if let drop = model.fileDrop {
                    FileDropView(model: model, drop: drop)
                } else if showsFileActionResult, let status = model.fileActionStatus {
                    FileActionStatusView(status: status, model: model)
                } else if let detail {
                    AgentDetailView(model: model, session: detail)
                } else if let chatThread {
                    ChatThreadView(model: model, chat: chatThread)
                } else {
                    VStack(alignment: .leading, spacing: 16) {
                        PanelTabBar(
                            selection: Binding(
                                get: { model.panelTab }, set: { model.panelTab = $0 }),
                            tabs: model.visibleTabs,
                            counts: model.tabCounts,
                            dots: model.tabDots,
                            showsHotKeyHint: model.showsHotKeyHint
                        )
                        PanelTabContent(model: model)
                    }
                }
            }
            .padding(.horizontal, Self.horizontalInset)
            .padding(.top, 12)
            .padding(.bottom, overflows ? Self.fadeHeight : 16)
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { height in
                if key == pageKey { contentHeight = height }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        // A chat opens on its newest message and follows a streaming answer as it grows.
        .defaultScrollAnchor(chatThread == nil ? .top : .bottom, for: .initialOffset)
        .defaultScrollAnchor(chatThread == nil ? .top : .bottom, for: .sizeChanges)
        // With a mouse attached macOS draws wide legacy scrollers; the bottom fade already
        // says more rows sit below, so the panel shows no scroller at all.
        .scrollIndicators(.never)
        .mask { fadeMask }
        .frame(height: visibleHeight)
    }

    private var footer: some View {
        VStack(spacing: 0) {
            if !isPushed && model.panelTab == .inbox && InboxFeed.showsClearAll(model.inboxItems) {
                InboxFooter(model: model)
                    .padding(.horizontal, Self.horizontalInset)
                    .padding(.bottom, 12)
            }
            if !isPushed && model.panelTab == .prs {
                PRLegendFooter(prs: model.prs)
                    .padding(.horizontal, Self.horizontalInset)
                    .padding(.bottom, 6)
            }
            if !isPushed && model.panelTab == .sessions && !model.planLimits.isEmpty {
                LimitsFooter(limits: model.planLimits)
                    .padding(.horizontal, Self.horizontalInset)
            }
            if !isPushed && model.panelTab == .shelf && !model.shelf.isEmpty {
                ShelfFooter(model: model)
                    .padding(.horizontal, Self.horizontalInset)
                    .padding(.bottom, 12)
            }
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.height) { footerHeight = $0 }
    }

    /// The plan limits on Sessions; on the shelf, the job at work and how the last one ended.
    private var belowFooter: some View {
        VStack(spacing: 0) {
            if !isDropPage, let status = model.fileActionStatus {
                FileActionStatusView(status: status, model: model)
                    .padding(.horizontal, Self.horizontalInset)
                    .padding(.bottom, 12)
            }
            if !isPushed && model.panelTab == .sessions && !model.planLimits.isEmpty {
                LimitsDetails(limits: model.planLimits)
                    .padding(.horizontal, Self.horizontalInset)
            }
            if !isPushed, model.panelTab == .shelf, let job = model.shelfJob {
                ShelfJobView(job: job, model: model)
                    .padding(.horizontal, Self.horizontalInset)
                    .padding(.bottom, 12)
            }
            if !isPushed, model.panelTab == .shelf, let notice = model.shelfNotice {
                ShelfNoticeView(notice: notice, model: model) { model.shelfNotice = nil }
                    .padding(.horizontal, Self.horizontalInset)
                    .padding(.bottom, 12)
            }
            if !isPushed, model.panelTab == .shelf, let notice = model.shelfJobNotice {
                ShelfNoticeView(notice: notice, model: model) { model.shelfJobNotice = nil }
                    .padding(.horizontal, Self.horizontalInset)
                    .padding(.bottom, 12)
            }
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.height) { belowHeight = $0 }
    }

    /// A bottom fade tells the user more rows sit below the edge.
    private var fadeMask: some View {
        VStack(spacing: 0) {
            Rectangle()
            if overflows {
                Rectangle().fill(Theme.fadeMask).frame(height: Self.fadeHeight)
            }
        }
    }

    /// Push: 12pt from the trailing side and a fade, 200ms strong ease-out; back is 150ms.
    private var pageAnimation: Animation {
        let duration = isPushed ? 0.2 : 0.15
        if reduceMotion { return .easeOut(duration: duration) }
        return .strongEaseOut(duration)
    }

    /// The leaving page only fades: SwiftUI keeps the transition it had when it was on screen,
    /// so a direction-dependent removal would slide the wrong way.
    private var pageTransition: AnyTransition {
        if reduceMotion { return .opacity }
        let offset: CGFloat = isPushed ? 12 : -12
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(x: offset)),
            removal: .opacity
        )
    }
}

/// One shipped tab's content. Errors that affect every tab sit on top of each.
private struct PanelTabContent: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let error = model.configError { ErrorBanner(text: error) }
            if let error = model.hotKeyError { ErrorBanner(text: error) }
            switch model.panelTab {
            case .inbox:
                InboxSection(model: model)
            case .sessions:
                SessionsSection(
                    sessions: model.sessions,
                    links: model.sessionLinks,
                    toolTags: model.toolTags,
                    gitPending: model.gitPendingSessionIDs,
                    tokens: model.sessionTokens
                ) { model.selectedAgentID = $0 }
                ReadyToCleanSection(model: model)
            case .prs:
                if let error = model.prError { ErrorBanner(text: error) }
                PullRequestsSection(
                    prs: model.prs, isLoading: !model.prsLoaded,
                    isRefreshing: model.prsRefreshing
                ) { model.refreshPullRequests() }
            case .cleaner:
                CleanerSection(model: model.cleaner)
            case .chat:
                ChatSection(model: model)
            case .shelf:
                ShelfSection(model: model)
            case .device:
                SimulatorSection(model: model.simulator)
            case .servers, .usage:
                EmptyView()
            }
        }
    }
}

struct ErrorBanner: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(Theme.statusWarning)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(CardBackground(fill: Theme.statusWarningFill))
    }
}

/// Radius 14 with 8 padding keeps 6pt controls concentric, and 14 + 12 panel inset meets the
/// panel's 26pt bottom corners.
struct CardBackground: View {
    var fill = Theme.surfaceCard

    var body: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(fill)
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Theme.surfaceCardRing, lineWidth: 1)
            )
    }
}

struct SectionHeader: View {
    let title: String
    let count: Int

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title).font(.headline)
            Text("\(count)")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Theme.textSecondary)
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(count)")
        .accessibilityAddTraits(.isHeader)
    }
}

/// Full-width rows and tiles pass 0.985, so a ~500pt row shrinks by a few points, not twenty.
struct PressScaleStyle: ButtonStyle {
    var scale: CGFloat = 0.97

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

/// Filled pill for Allow/Deny; radius 6 sits concentric inside the 14pt card's 8pt padding.
struct ActionButtonStyle: ButtonStyle {
    let fill: Color

    func makeBody(configuration: Configuration) -> some View {
        ActionButtonBody(configuration: configuration, fill: fill)
    }
}

private struct ActionButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let fill: Color
    @State private var isHovered = false

    var body: some View {
        configuration.label
            .font(.caption.weight(.semibold))
            .foregroundStyle(Theme.actionLabel)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .frame(minWidth: 64)
            .background {
                // A white wash, not .brightness: brightness cannot lift a translucent white
                // fill or the white label, so Deny showed no hover at all.
                let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
                shape.fill(fill)
                shape.fill(Color.white.opacity(isHovered ? 0.08 : 0))
            }
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .onHover { isHovered = $0 }
            .animation(.easeOut(duration: 0.15), value: isHovered)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

/// Leading column shared by session and PR rows, so titles in both sections start on one edge.
let glyphColumnWidth: CGFloat = 28

extension Animation {
    static func strongEaseOut(_ duration: Double) -> Animation {
        .timingCurve(0.23, 1, 0.32, 1, duration: duration)
    }
}
