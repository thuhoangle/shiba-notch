import AppKit
import NotchCore
import SwiftUI

/// The black surface hanging from the notch, or grown from the pill. Size and radii animate on
/// the render path, so expanding never re-lays out the window or the content inside it.
struct NotchShape: Shape {
    var width: CGFloat
    var height: CGFloat
    var bottomRadius: CGFloat
    /// Zero under the notch, where the shape meets the screen edge.
    var topRadius: CGFloat = 0

    var animatableData: AnimatablePair<
        AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>
    > {
        get {
            AnimatablePair(
                AnimatablePair(width, height), AnimatablePair(bottomRadius, topRadius))
        }
        set {
            width = newValue.first.first
            height = newValue.first.second
            bottomRadius = newValue.second.first
            topRadius = newValue.second.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let surface = CGRect(x: rect.midX - width / 2, y: rect.minY, width: width, height: height)
        let limit = min(width / 2, height / 2)
        let bottom = max(0, min(bottomRadius, limit))
        let top = max(0, min(topRadius, limit))
        return UnevenRoundedRectangle(
            topLeadingRadius: top,
            bottomLeadingRadius: bottom,
            bottomTrailingRadius: bottom,
            topTrailingRadius: top,
            style: .continuous
        )
        .path(in: surface)
    }
}

private struct RevealEffect: ViewModifier {
    let hidden: Bool

    func body(content: Content) -> some View {
        content
            .opacity(hidden ? 0 : 1)
            .scaleEffect(hidden ? 0.96 : 1, anchor: .top)
            .blur(radius: hidden ? 4 : 0)
    }
}

struct NotchRootView: View {
    let model: AppModel
    let layout: NotchLayout
    let onCollapse: () -> Void
    let onOpenApprovals: () -> Void
    let onShowChanges: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let collapsedRadius: CGFloat = 10
    private static let bannerRadius: CGFloat = 20
    private static let expandedRadius: CGFloat = 26

    private var isExpanded: Bool { layout.isExpanded }
    private var mode: NotchMode { layout.mode }
    private var geometry: NotchGeometry { layout.geometry }

    var body: some View {
        ZStack(alignment: .top) {
            surface
            content.clipShape(reduceMotion ? expandedShape : currentShape)
            if geometry.isPill {
                currentShape
                    .stroke(Theme.pillEdge, lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: geometry.expandedWidth, height: geometry.detailMaxHeight, alignment: .top)
        .padding(.top, geometry.topInset)
        .animation(
            reduceMotion ? nil : .spring(duration: 0.25, bounce: 0), value: model.wingActivity)
        .animation(
            reduceMotion ? nil : .spring(duration: 0.3, bounce: 0),
            value: layout.expandedHeight
        )
        .animation(morphAnimation, value: mode)
        // Outside the morph so a mode change keeps the morph's timing.
        .animation(bannerHeightAnimation, value: bannerHeight)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
        .foregroundStyle(Theme.textPrimary)
        .preferredColorScheme(.dark)
    }

    /// With reduce motion the three sizes crossfade instead of morphing.
    private var surface: some View {
        surfaceFill.shadow(
            color: geometry.isPill ? Theme.pillShadow : .clear, radius: 6, y: 2)
    }

    @ViewBuilder private var surfaceFill: some View {
        if reduceMotion {
            ZStack(alignment: .top) {
                collapsedShape.fill(Theme.notchBackground)
                bannerShape.fill(Theme.notchBackground).opacity(mode == .banner ? 1 : 0)
                expandedShape.fill(Theme.notchBackground).opacity(isExpanded ? 1 : 0)
            }
        } else {
            currentShape.fill(Theme.notchBackground)
        }
    }

    private var content: some View {
        ZStack(alignment: .top) {
            collapsedContent.frame(height: geometry.collapsedHeight)
            .opacity(isExpanded ? 0 : 1)
            .animation(wingsAnimation, value: isExpanded)
            .accessibilityHidden(isExpanded)
            if mode == .banner, let banner = model.banner {
                bannerView(banner)
                    .padding(.top, geometry.collapsedHeight)
                    .frame(width: geometry.bannerWidth, height: bannerHeight, alignment: .top)
                    .transition(bannerTransition)
            }
            if isExpanded {
                ExpandedNotchView(
                    model: model,
                    notchHeight: geometry.headerHeight,
                    notchWidth: geometry.cutoutWidth,
                    tabMaxHeight: geometry.maxExpandedHeight,
                    detailMaxHeight: geometry.detailMaxHeight,
                    onHeightChange: { layout.expandedHeight = $0 },
                    onCollapse: onCollapse
                )
                .frame(width: geometry.expandedWidth)
                .transition(revealTransition)
            }
        }
        .animation(revealAnimation, value: mode)
        .frame(width: geometry.expandedWidth, height: geometry.detailMaxHeight, alignment: .top)
    }

    @ViewBuilder private var collapsedContent: some View {
        if geometry.isPill {
            CollapsedPillView(activity: model.wingActivity, summary: model.collapsedSummary)
        } else {
            CollapsedNotchView(
                activity: model.wingActivity,
                summary: model.collapsedSummary,
                notchWidth: geometry.cutoutWidth
            )
        }
    }

    @ViewBuilder private func bannerView(_ banner: NotchBanner) -> some View {
        switch banner {
        case let .approval(approval, waitingCount):
            ApprovalBanner(
                approval: approval,
                waitingCount: waitingCount,
                decide: { model.decide(id: $0, decision: $1) },
                onOpen: onOpenApprovals,
                appName: model.focusAppName(sessionID: approval.sessionId),
                openSession: { model.focus(sessionID: approval.sessionId) },
                onTyping: { model.onBannerTyping?($0) }
            )
        case let .completion(completion, othersCount):
            CompletionBanner(
                completion: completion,
                othersCount: othersCount,
                captures: model.capturePair(for: completion),
                onShowChanges: model.canShowChanges(sessionId: completion.sessionId)
                    ? { onShowChanges(completion.sessionId) } : nil
            ) {
                model.openCompletion(completion)
            }
        case let .simulatorShutdown(offer):
            SimulatorShutdownBanner(
                offer: offer,
                shutDown: model.shutDownOfferedSimulators,
                dismiss: model.dismissSimulatorOffer)
        }
    }

    /// A pill is a capsule: its radius is half its height.
    private var collapsedShape: NotchShape {
        let radius = geometry.isPill ? geometry.collapsedHeight / 2 : Self.collapsedRadius
        return shape(
            width: geometry.collapsedWidth(for: model.wingActivity),
            height: geometry.collapsedHeight,
            radius: radius
        )
    }

    private var expandedShape: NotchShape {
        shape(
            width: geometry.expandedWidth,
            height: layout.expandedHeight,
            radius: Self.expandedRadius
        )
    }

    private var bannerHeight: CGFloat {
        geometry.bannerHeight(isQuestion: model.banner?.isQuestion == true)
    }

    private var bannerShape: NotchShape {
        shape(width: geometry.bannerWidth, height: bannerHeight, radius: Self.bannerRadius)
    }

    /// Under the notch the top corners meet the screen edge; a pill rounds all four.
    private func shape(width: CGFloat, height: CGFloat, radius: CGFloat) -> NotchShape {
        NotchShape(
            width: width,
            height: height,
            bottomRadius: radius,
            topRadius: geometry.isPill ? radius : 0
        )
    }

    private var currentShape: NotchShape {
        switch mode {
        case .collapsed: collapsedShape
        case .banner: bannerShape
        case .expanded: expandedShape
        }
    }

    /// Shrinking waits for the content to fade first, so nothing is clipped mid-shrink.
    private var morphAnimation: Animation? {
        if layout.isKeyboardDriven { return nil }
        if reduceMotion { return .easeInOut(duration: 0.15) }
        return layout.isGrowing
            ? .spring(duration: 0.35, bounce: 0)
            : .spring(duration: 0.28, bounce: 0).delay(0.08)
    }

    private var bannerHeightAnimation: Animation? {
        if layout.isKeyboardDriven || reduceMotion { return nil }
        return .spring(duration: 0.3, bounce: 0)
    }

    /// On collapse the wings wait for the panel content to leave before fading back in.
    private var wingsAnimation: Animation? {
        if layout.isKeyboardDriven { return nil }
        if reduceMotion { return .easeOut(duration: 0.15) }
        return isExpanded ? .easeOut(duration: 0.1) : .easeOut(duration: 0.15).delay(0.18)
    }

    /// Content appears once the shape has mostly grown, and leaves before it shrinks.
    private var revealAnimation: Animation? {
        if layout.isKeyboardDriven { return nil }
        if reduceMotion { return .easeInOut(duration: 0.15) }
        return layout.isGrowing ? .easeOut(duration: 0.2).delay(0.12) : .easeOut(duration: 0.1)
    }

    private var revealTransition: AnyTransition {
        if reduceMotion { return .opacity }
        return .modifier(active: RevealEffect(hidden: true), identity: RevealEffect(hidden: false))
    }

    /// When the panel grows out of a banner, the banner leaves at once instead of riding the
    /// panel's delayed reveal, so the two never show together.
    private var bannerTransition: AnyTransition {
        .asymmetric(
            insertion: revealTransition,
            removal: revealTransition.animation(.easeOut(duration: 0.1))
        )
    }
}

/// Stays mounted at opacity 0 while expanded, so it runs no repeating effect: one would keep
/// drawing behind the expanded panel, and a dismissed notch must not nag. Each wing holds one
/// item of the current `WingActivity`: the leading wing its glyph, the trailing wing a count.
struct CollapsedNotchView: View {
    let activity: WingActivity?
    let summary: String
    let notchWidth: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let outerInset: CGFloat = 10

    var body: some View {
        HStack(spacing: 0) {
            // Fixed clear wings with the content overlaid: an EmptyView takes no width even
            // inside .frame(width:), which shifted the row half a wing off the notch.
            Color.clear
                .frame(width: NotchGeometry.wingWidth)
                .overlay(alignment: .leading) { leading.padding(.leading, Self.outerInset) }
            Color.clear.frame(width: notchWidth)
            Color.clear
                .frame(width: NotchGeometry.wingWidth)
                .overlay(alignment: .trailing) { trailing.padding(.trailing, Self.outerInset) }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.25, bounce: 0), value: activity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary)
    }

    @ViewBuilder private var leading: some View {
        switch activity {
        case .session(let phase, _):
            MiniAvatar(phase: phase).transition(.opacity)
        case .done:
            Image(systemName: "checkmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Theme.statusSuccess)
                .frame(width: 10, height: 10)
                .transition(.opacity)
        case .shelf:
            ShelfWingGlyph(size: 11).transition(.opacity)
        case nil:
            EmptyView()
        }
    }

    /// A count of 1 says nothing the glyph does not, so the wing stays empty.
    @ViewBuilder private var trailing: some View {
        switch activity {
        case .session(let phase, let count) where count > 1:
            WingCount(count: count, color: phase.textColor)
        case .done(let count) where count > 1:
            WingCount(count: count, color: Theme.statusSuccess)
        case .shelf(let count) where count > 1:
            WingCount(count: count, color: Theme.textSecondary)
        case .session, .done, .shelf, nil:
            EmptyView()
        }
    }

    /// Built from every session: the wings show only the highest-priority one.
    static func spokenSummary(_ sessions: [AgentSession], activity: WingActivity?) -> String {
        var parts: [String] = []
        if case .done(let count) = activity { parts.append("\(count) just finished") }
        if case .shelf(let count) = activity {
            parts.append(count == 1 ? "1 file on the shelf" : "\(count) files on the shelf")
        }
        if sessions.isEmpty {
            parts.append("No Claude sessions")
            return parts.joined(separator: ", ")
        }
        parts.append(sessions.count == 1 ? "1 session" : "\(sessions.count) sessions")
        let phases: [AgentPhase] = [.waitingForApproval, .needsInput, .working]
        for phase in phases {
            let count = sessions.filter { $0.phase == phase }.count
            if count > 0 { parts.append("\(count) \(phase.label.lowercased())") }
        }
        return parts.joined(separator: ", ")
    }
}

/// The notchless stand-in for the wings: the same glyph and count in a capsule sized to them.
/// With nothing running it shows a dim paw, so there is always something to hover.
struct CollapsedPillView: View {
    let activity: WingActivity?
    let summary: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: PillMetrics.spacing) {
            glyph.frame(width: PillMetrics.glyphSize, height: PillMetrics.glyphSize)
            if PillMetrics.showsCount(activity) {
                count.frame(width: PillMetrics.countWidth)
            }
        }
        .padding(.horizontal, PillMetrics.horizontalInset)
        .frame(width: PillMetrics.width(for: activity))
        .animation(reduceMotion ? nil : .spring(duration: 0.25, bounce: 0), value: activity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary)
    }

    @ViewBuilder private var glyph: some View {
        switch activity {
        case .session(let phase, _):
            MiniAvatar(phase: phase).transition(.opacity)
        case .done:
            Image(systemName: "checkmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Theme.statusSuccess)
                .transition(.opacity)
        case .shelf:
            ShelfWingGlyph(size: 12).transition(.opacity)
        case nil:
            PawGlyph()
                .fill(Theme.textTertiary)
                .frame(width: 11, height: 11)
                .transition(.opacity)
        }
    }

    @ViewBuilder private var count: some View {
        switch activity {
        case .session(let phase, let count):
            WingCount(count: count, color: phase.textColor)
        case .done(let count):
            WingCount(count: count, color: Theme.statusSuccess)
        case .shelf(let count):
            WingCount(count: count, color: Theme.textSecondary)
        case nil:
            EmptyView()
        }
    }
}

/// The tray the wings show while files wait on the shelf.
struct ShelfWingGlyph: View {
    let size: CGFloat

    var body: some View {
        Image(systemName: "tray.full.fill")
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(Theme.statusAttention)
            .frame(width: size + 2, height: size + 2)
    }
}

private struct WingCount: View {
    let count: Int
    let color: Color

    var body: some View {
        Text(count > 9 ? "9+" : "\(count)")
            .font(.system(size: 10, weight: .semibold).monospacedDigit())
            .foregroundStyle(color)
            .fixedSize()
            .transition(.opacity)
    }
}
