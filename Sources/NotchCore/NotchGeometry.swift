import CoreGraphics

/// One display as the panel needs it, in AppKit screen coordinates (origin bottom-left).
public struct ScreenSnapshot: Equatable, Sendable {
    /// The display's UUID, which survives a replug and a restart; nil when macOS gives none.
    public var id: String?
    public var frame: CGRect
    public var visibleFrame: CGRect
    public var safeAreaTop: CGFloat
    /// Widths of the menu bar either side of the camera housing; nil on a display without one.
    public var auxiliaryTopLeftWidth: CGFloat?
    public var auxiliaryTopRightWidth: CGFloat?

    public init(
        id: String? = nil,
        frame: CGRect,
        visibleFrame: CGRect,
        safeAreaTop: CGFloat = 0,
        auxiliaryTopLeftWidth: CGFloat? = nil,
        auxiliaryTopRightWidth: CGFloat? = nil
    ) {
        self.id = id
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.safeAreaTop = safeAreaTop
        self.auxiliaryTopLeftWidth = auxiliaryTopLeftWidth
        self.auxiliaryTopRightWidth = auxiliaryTopRightWidth
    }

    var hasNotch: Bool { auxiliaryTopLeftWidth != nil && auxiliaryTopRightWidth != nil }

    /// Zero while the menu bar is hidden: auto-hide, or a full-screen space.
    var menuBarHeight: CGFloat { max(0, frame.maxY - visibleFrame.maxY) }
}

/// One notch or pill and the display it sits on. The display picker's choice gives one of
/// these, or one for every attached display.
public struct NotchPlacement: Equatable, Sendable {
    /// What the picker stores for every display at once, in place of one display's id.
    public static let allDisplays = "all"

    public let screenFrame: CGRect
    public let geometry: NotchGeometry

    public static func all(from screens: [ScreenSnapshot], choice: String?) -> [NotchPlacement] {
        let shown = choice == allDisplays
            ? screens
            : NotchGeometry.screen(from: screens, preferring: choice).map { [$0] } ?? []
        return shown.map { NotchPlacement(screenFrame: $0.frame, geometry: NotchGeometry(on: $0)) }
    }

    /// The placement whose display holds `point`, or the first while the point is on none.
    public static func index(at point: CGPoint, in placements: [NotchPlacement]) -> Int? {
        placements.firstIndex { $0.screenFrame.contains(point) } ?? placements.indices.first
    }
}

/// Where the panel hangs: from the camera housing, or from a drawn pill in the menu bar.
public enum NotchStyle: Equatable, Sendable {
    case notch
    case pill
}

/// The pill drawn on a display without a notch. It sits inside the menu bar band, where the
/// notch would be: the centre of the menu bar is the one stretch macOS keeps clear of menus and
/// status items, while the strip under it holds every maximized window's title or tab bar.
public enum PillMetrics {
    public static let height: CGFloat = 22
    public static let horizontalInset: CGFloat = 8
    public static let glyphSize: CGFloat = 16
    public static let spacing: CGFloat = 4
    public static let countWidth: CGFloat = 14
    /// Room for "100%".
    public static let percentWidth: CGFloat = 28
    /// The expanded header: the pill's 22pt is too short for the summary and settings button.
    public static let headerHeight: CGFloat = 32
    /// Used while the menu bar is hidden, so the pill keeps its place instead of hugging the edge.
    public static let defaultMenuBarHeight: CGFloat = 24
    /// Room around the panel for the drawn shadow; the window itself has none.
    public static let shadowMargin: CGFloat = 16

    /// A count shows only past one, matching the notch's trailing wing.
    public static func width(for activity: WingActivity?, theme: AvatarTheme) -> CGFloat {
        let glyphRow = 2 * horizontalInset + glyphWidth(for: activity, theme: theme)
        if case .limit = activity { return glyphRow + spacing + percentWidth }
        return showsCount(activity) ? glyphRow + spacing + countWidth : glyphRow
    }

    /// The 24px sprites need 24pt: at 16pt they would round down to one device pixel per pixel.
    public static func glyphWidth(for activity: WingActivity?, theme: AvatarTheme) -> CGFloat {
        theme.wingSprite(for: activity)?.wingWidth ?? glyphSize
    }

    public static func showsCount(_ activity: WingActivity?) -> Bool {
        switch activity {
        case .session(_, let count), .done(let count), .failingCI(let count):
            count > 1
        case .limit, nil: false
        }
    }
}

public struct NotchGeometry: Equatable, Sendable {
    // 10pt outer inset + 16pt avatar + 12pt clear of the camera housing; a 24pt one sits 7pt in
    // and keeps 7pt clear.
    public static let wingWidth: CGFloat = 38
    public static let expandedSize = CGSize(width: 560, height: 420)
    public static let bannerMinWidth: CGFloat = 500
    /// Fixed, not measured: the hit rect must match the banner on the frame it appears.
    public static let bannerContentHeight: CGFloat = 56
    /// A question gets a second row so its chips have the full width.
    public static let questionBannerContentHeight: CGFloat = 92
    public static let detailHeightCap: CGFloat = 640
    public static let detailScreenMargin: CGFloat = 80

    /// A 200×32 notch on a 1440×900 screen, for layouts drawn before a screen is known.
    public static let placeholder = NotchGeometry(
        style: .notch,
        screenTop: 900,
        screenHeight: 900,
        centerX: 720,
        notchSize: CGSize(width: 200, height: 32)
    )

    public static func bannerContentHeight(isQuestion: Bool) -> CGFloat {
        isQuestion ? questionBannerContentHeight : bannerContentHeight
    }

    public let style: NotchStyle
    public let screenTop: CGFloat
    public let screenHeight: CGFloat
    public let centerX: CGFloat
    /// The camera housing; zero for a pill.
    public let notchSize: CGSize
    /// From the screen's top edge to the top of the drawn shape.
    public let topInset: CGFloat

    public init(
        style: NotchStyle,
        screenTop: CGFloat,
        screenHeight: CGFloat,
        centerX: CGFloat,
        notchSize: CGSize = .zero,
        topInset: CGFloat = 0
    ) {
        self.style = style
        self.screenTop = screenTop
        self.screenHeight = screenHeight
        self.centerX = centerX
        self.notchSize = notchSize
        self.topInset = topInset
    }

    /// UserDefaults key for the display the user picked in Settings; unset means automatic.
    public static let displayKey = "notchDisplay"

    /// The display with the `preferred` id while it is attached. Otherwise the notched screen
    /// whenever one is attached, so a notched Mac looks the same with or without an external
    /// display. Otherwise the primary screen, which `NSScreen.screens` lists first: it holds
    /// the menu bar and stays put while focus moves between displays. A closed lid drops the
    /// built-in display from the list, so clamshell picks the primary.
    static func screen(
        from screens: [ScreenSnapshot], preferring preferred: String?
    ) -> ScreenSnapshot? {
        let picked = preferred.flatMap { id in screens.first { $0.id == id } }
        return picked ?? screens.first(where: \.hasNotch) ?? screens.first
    }

    public static func choose(
        from screens: [ScreenSnapshot], preferring preferred: String? = nil
    ) -> NotchGeometry? {
        screen(from: screens, preferring: preferred).map(NotchGeometry.init(on:))
    }

    init(on screen: ScreenSnapshot) {
        if let left = screen.auxiliaryTopLeftWidth, let right = screen.auxiliaryTopRightWidth {
            let width = screen.frame.width - left - right
            self.init(
                style: .notch,
                screenTop: screen.frame.maxY,
                screenHeight: screen.frame.height,
                centerX: screen.frame.minX + left + width / 2,
                notchSize: CGSize(width: width, height: screen.safeAreaTop)
            )
            return
        }
        let menuBar = screen.menuBarHeight > 0
            ? screen.menuBarHeight : PillMetrics.defaultMenuBarHeight
        self.init(
            style: .pill,
            screenTop: screen.frame.maxY,
            screenHeight: screen.frame.height,
            centerX: screen.frame.midX,
            topInset: max(0, ((menuBar - PillMetrics.height) / 2).rounded(.down))
        )
    }

    public var isPill: Bool { style == .pill }

    /// The gap the header and wings leave for the camera housing.
    public var cutoutWidth: CGFloat { notchSize.width }

    public var collapsedHeight: CGFloat { isPill ? PillMetrics.height : notchSize.height }

    /// The expanded panel's top row, beside the housing or across the top of the pill.
    public var headerHeight: CGFloat { isPill ? PillMetrics.headerHeight : notchSize.height }

    /// Dots go on wings beside the notch: pixels under the camera housing are not visible.
    /// A pill always shows, so the pointer has something to hover while nothing runs.
    public func collapsedWidth(for activity: WingActivity?, theme: AvatarTheme) -> CGFloat {
        if isPill { return PillMetrics.width(for: activity, theme: theme) }
        return notchSize.width + (activity != nil ? 2 * Self.wingWidth : 0)
    }

    public var expandedWidth: CGFloat {
        max(Self.expandedSize.width, notchSize.width + 2 * Self.wingWidth)
    }

    public var maxExpandedHeight: CGFloat {
        max(Self.expandedSize.height, headerHeight)
    }

    /// A pushed detail view may grow past the tab height, never closer than 80pt to the bottom.
    public var detailMaxHeight: CGFloat {
        let room = screenHeight - topInset - Self.detailScreenMargin
        return max(maxExpandedHeight, min(Self.detailHeightCap, room))
    }

    public var bannerWidth: CGFloat {
        let widest = collapsedWidth(for: .session(phase: .working, count: 2), theme: .zoo)
        return min(expandedWidth, max(Self.bannerMinWidth, widest))
    }

    public func bannerHeight(isQuestion: Bool) -> CGFloat {
        min(maxExpandedHeight, collapsedHeight + Self.bannerContentHeight(isQuestion: isQuestion))
    }

    private var margin: CGFloat { isPill ? PillMetrics.shadowMargin : 0 }

    /// The panel's one fixed frame; expand and collapse happen inside it in SwiftUI.
    public func panelFrame() -> CGRect {
        let width = expandedWidth + 2 * margin
        let height = topInset + detailMaxHeight + margin
        return CGRect(x: centerX - width / 2, y: screenTop - height, width: width, height: height)
    }

    /// A shape of this size as drawn, in screen coordinates.
    public func visibleRect(width: CGFloat, height: CGFloat) -> CGRect {
        CGRect(x: centerX - width / 2, y: screenTop - topInset - height, width: width, height: height)
    }

    /// Reaches past the screen's top edge: the pointer pinned there reports y == screenTop,
    /// and a pill inset below the edge must still catch a flick to the top of the screen.
    public func hitRect(_ visible: CGRect) -> CGRect {
        CGRect(x: visible.minX, y: visible.minY, width: visible.width,
               height: screenTop + 1 - visible.minY)
    }
}
