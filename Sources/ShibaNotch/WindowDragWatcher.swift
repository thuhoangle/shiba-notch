import AppKit
import ApplicationServices
import NotchCore
import os

/// Another app's window, held through Accessibility.
@MainActor
struct DraggedWindow {
    let element: AXUIElement
    let pid: pid_t
    let origin: CGPoint
    let size: CGSize

    private static let messagingTimeout: Float = 0.1
    nonisolated private static let log = Logger(subsystem: "dev.shiba.notch", category: "snap")

    /// The window under an AppKit screen point, or nil over the desktop, the menu bar or this
    /// app's own windows.
    static func under(_ location: CGPoint) -> DraggedWindow? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, messagingTimeout)
        let flipped = ScreenFlip.point(location, primaryHeight: primaryHeight)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(
            system, Float(flipped.x), Float(flipped.y), &hit) == .success, let hit
        else { return nil }
        var pid: pid_t = 0
        AXUIElementGetPid(hit, &pid)
        guard pid != ProcessInfo.processInfo.processIdentifier,
              let window = window(containing: hit),
              let origin = point(of: window), let size = size(of: window) else { return nil }
        AXUIElementSetMessagingTimeout(window, messagingTimeout)
        return DraggedWindow(element: window, pid: pid, origin: origin, size: size)
    }

    /// Moved, and the same size: the title bar was dragged, not an edge or the content.
    func isBeingMoved() -> Bool {
        guard let now = Self.point(of: element), let nowSize = Self.size(of: element) else {
            return false
        }
        return now != origin && nowSize == size
    }

    /// Whether the window now sits at `frame`, AppKit coordinates.
    func isPlaced(at frame: CGRect) -> Bool {
        let target = ScreenFlip.toAccessibility(frame, primaryHeight: Self.primaryHeight)
        return Self.point(of: element) == target.origin && Self.size(of: element) == target.size
    }

    /// Size, then position, then size again: a window too tall for where it is cannot take
    /// its new size until it has moved.
    func place(in frame: CGRect) {
        let target = ScreenFlip.toAccessibility(frame, primaryHeight: Self.primaryHeight)
        guard Self.isSettable(kAXPositionAttribute, of: element),
              Self.isSettable(kAXSizeAttribute, of: element) else {
            Self.log.notice("the window refused to move or resize")
            return
        }
        Self.set(size: target.size, of: element)
        Self.set(point: target.origin, of: element)
        Self.set(size: target.size, of: element)
    }

    private static var primaryHeight: CGFloat {
        NSScreen.screens.first?.frame.height ?? 0
    }

    private static func window(containing element: AXUIElement) -> AXUIElement? {
        if role(of: element) == kAXWindowRole { return element }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &value)
            == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return (value as! AXUIElement)
    }

    private static func role(of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value)
        return value as? String
    }

    private static func point(of element: AXUIElement) -> CGPoint? {
        guard let value = axValue(kAXPositionAttribute, of: element) else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(value, .cgPoint, &point) ? point : nil
    }

    private static func size(of element: AXUIElement) -> CGSize? {
        guard let value = axValue(kAXSizeAttribute, of: element) else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(value, .cgSize, &size) ? size : nil
    }

    private static func axValue(_ attribute: String, of element: AXUIElement) -> AXValue? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID()
        else { return nil }
        return (value as! AXValue)
    }

    private static func isSettable(_ attribute: String, of element: AXUIElement) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable)
            == .success && settable.boolValue
    }

    private static func set(point: CGPoint, of element: AXUIElement) {
        var point = point
        guard let value = AXValueCreate(.cgPoint, &point) else { return }
        AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
    }

    private static func set(size: CGSize, of element: AXUIElement) {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { return }
        AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value)
    }
}

/// Follows the mouse while Snap zones is on and Accessibility is allowed, and tells the panels
/// when a window's title bar is being dragged and when it is let go. A held button alone means
/// nothing: text selection and sliders hold it too.
@MainActor
final class WindowDragWatcher {
    /// The pointer, in AppKit screen coordinates, while a window is being moved.
    var onDrag: ((CGPoint) -> Void)?
    /// Where the button came up, and the window that was moved.
    var onDrop: ((CGPoint, DraggedWindow) -> Void)?
    /// Whether a point is close enough to a notch to ask if a window is moving. Asking is two
    /// synchronous calls into the other app, too many for every event of a text selection.
    var isNearNotch: ((CGPoint) -> Bool)?

    private var monitors: [Any] = []
    private var candidate: DraggedWindow?
    private var isMoving = false

    var isRunning: Bool { !monitors.isEmpty }

    func setRunning(_ running: Bool) {
        if running, !isRunning, WindowAccess.isTrusted {
            start()
        } else if !running || !WindowAccess.isTrusted {
            stop()
        }
    }

    private func start() {
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            let type = event.type
            MainActor.assumeIsolated { self?.handle(type) }
        }) {
            monitors = [monitor]
        }
    }

    private func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        reset()
    }

    private func handle(_ type: NSEvent.EventType) {
        let location = NSEvent.mouseLocation
        switch type {
        case .leftMouseDown:
            reset()
            candidate = DraggedWindow.under(location)
        case .leftMouseDragged:
            guard let candidate else { return }
            if !isMoving, isNearNotch?(location) == true {
                isMoving = candidate.isBeingMoved()
            }
            if isMoving { onDrag?(location) }
        case .leftMouseUp:
            if isMoving, let candidate { onDrop?(location, candidate) }
            reset()
        default:
            break
        }
    }

    private func reset() {
        candidate = nil
        isMoving = false
    }
}
