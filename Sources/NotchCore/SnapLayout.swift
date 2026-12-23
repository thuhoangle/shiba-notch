import CoreGraphics

/// A way to split a display among windows. The notch draws each layout as a small screen
/// whose parts are drop targets.
public enum SnapLayout: String, CaseIterable, Sendable {
    case halves
    case full
    case quarters
    case thirds
    case focus

    public var title: String {
        switch self {
        case .halves: "Halves"
        case .full: "Full screen"
        case .quarters: "Quarters"
        case .thirds: "Thirds"
        case .focus: "Focus"
        }
    }

    /// Each part as a fraction of the display, origin top-left, so it reads like the drawing.
    public var parts: [CGRect] {
        switch self {
        case .halves:
            [CGRect(x: 0, y: 0, width: 0.5, height: 1), CGRect(x: 0.5, y: 0, width: 0.5, height: 1)]
        case .full:
            [CGRect(x: 0, y: 0, width: 1, height: 1)]
        case .quarters:
            [
                CGRect(x: 0, y: 0, width: 0.5, height: 0.5),
                CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5),
                CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5),
                CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5),
            ]
        case .thirds:
            (0..<3).map { CGRect(x: CGFloat($0) / 3, y: 0, width: 1.0 / 3, height: 1) }
        case .focus:
            Self.focusParts
        }
    }

    public func partName(_ index: Int) -> String {
        switch (self, index) {
        case (.halves, 0): "Left half"
        case (.halves, _): "Right half"
        case (.full, _): "Full screen"
        case (.quarters, 0): "Top left quarter"
        case (.quarters, 1): "Top right quarter"
        case (.quarters, 2): "Bottom left quarter"
        case (.quarters, _): "Bottom right quarter"
        case (.thirds, 0): "Left third"
        case (.thirds, 1): "Middle third"
        case (.thirds, _): "Right third"
        case (.focus, 0): "Focus, large window"
        case (.focus, 1): "Focus, top side window"
        case (.focus, _): "Focus, bottom side window"
        }
    }

    /// One large window with two smaller ones stacked beside it: the large one first, then the
    /// top and bottom side windows. Fractions of the display, origin top-left. The large one
    /// takes 60%, so the side column keeps about 600pt on a 1512pt display, enough for a chat
    /// or a terminal; 2/3 would only repeat Thirds.
    static let focusParts: [CGRect] = {
        let large = 0.6
        let side = 1 - large
        return [
            CGRect(x: 0, y: 0, width: large, height: 1),
            CGRect(x: large, y: 0, width: side, height: 0.5),
            CGRect(x: large, y: 0.5, width: side, height: 0.5),
        ]
    }()
}

/// One part of one layout: what a window is dropped on.
public struct SnapSlot: Hashable, Sendable {
    public let layout: SnapLayout
    public let index: Int

    public init(layout: SnapLayout, index: Int) {
        self.layout = layout
        self.index = index
    }

    public static var all: [SnapSlot] {
        SnapLayout.allCases.flatMap { layout in
            layout.parts.indices.map { SnapSlot(layout: layout, index: $0) }
        }
    }

    public var name: String { layout.partName(index) }

    /// The window frame for this slot on a display's visible frame, in AppKit coordinates
    /// (origin bottom-left), rounded to whole points so neighbours meet without a gap.
    public func frame(in visible: CGRect) -> CGRect {
        let part = layout.parts[index]
        let minX = (visible.minX + part.minX * visible.width).rounded()
        let maxX = (visible.minX + part.maxX * visible.width).rounded()
        let top = (visible.maxY - part.minY * visible.height).rounded()
        let bottom = (visible.maxY - part.maxY * visible.height).rounded()
        return CGRect(x: minX, y: bottom, width: maxX - minX, height: top - bottom)
    }
}

/// Accessibility puts the origin at the top-left of the primary display, y going down; AppKit
/// puts it at the bottom-left, y going up.
public enum ScreenFlip {
    public static func toAccessibility(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    public static func point(_ point: CGPoint, primaryHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: primaryHeight - point.y)
    }
}
