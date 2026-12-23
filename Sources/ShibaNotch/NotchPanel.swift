import AppKit
import NotchCore
import Quartz
import SwiftUI

final class NotchPanel: NSPanel {
    var allowsKey = false
    /// A click that needs the keyboard (a text field) landed while the panel can't take it.
    var onClickNeedingKey: (() -> Void)?

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 420),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        isReleasedWhenClosed = false
        appearance = NSAppearance(named: .darkAqua)
        // The window is always expanded-size; only the visible shape may take the mouse.
        ignoresMouseEvents = true
        acceptsMouseMovedEvents = true
    }

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }

    /// With no main menu nothing maps Command-X/C/V/A/Z to the edit actions, so the panel
    /// sends them along the responder chain to the focused field.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags
        if let shortcut = EditShortcut.matching(
            key: event.charactersIgnoringModifiers ?? "",
            command: flags.contains(.command), shift: flags.contains(.shift),
            option: flags.contains(.option), control: flags.contains(.control)),
           NSApp.sendAction(Self.selector(for: shortcut), to: nil, from: self) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private static func selector(for shortcut: EditShortcut) -> Selector {
        switch shortcut {
        case .cut: #selector(NSText.cut(_:))
        case .copy: #selector(NSText.copy(_:))
        case .paste: #selector(NSText.paste(_:))
        case .selectAll: #selector(NSText.selectAll(_:))
        case .undo: Selector(("undo:"))
        case .redo: Selector(("redo:"))
        }
    }

    /// AppKit decides on mouse-down whether a click makes the panel key, before any SwiftUI
    /// gesture runs, so a hover-opened panel is pinned here and the same click then places
    /// the caret. SwiftUI's hosting view answers needsPanelToBecomeKey for the field under it.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, !isKeyWindow, let contentView,
           contentView.hitTest(event.locationInWindow)?.needsPanelToBecomeKey == true {
            onClickNeedingKey?()
        }
        super.sendEvent(event)
    }
}

/// Clicks on a non-key panel must act on the first click instead of only focusing it.
/// The tracking area makes the app receive mouse-moved events while the pointer is over the
/// panel, where the global monitor (other apps only) cannot see them.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    private var pointerArea: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard pointerArea == nil else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        pointerArea = area
    }
}

extension NotchPlacement {
    @MainActor
    static func current() -> [NotchPlacement] {
        all(
            from: NSScreen.screens.map(ScreenSnapshot.init),
            choice: UserDefaults.standard.string(forKey: NotchGeometry.displayKey))
    }
}

extension NotchGeometry {
    /// The notch on the display the pointer is on, or the first one shown.
    @MainActor
    static func current() -> NotchGeometry? {
        let placements = NotchPlacement.current()
        return NotchPlacement.index(at: NSEvent.mouseLocation, in: placements)
            .map { placements[$0].geometry }
    }
}

extension NSScreen {
    /// What the display picker stores: a display's number changes across restarts and ports.
    var displayUUID: String? {
        let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
        guard let displayID = number as? CGDirectDisplayID,
              let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue()
        else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }
}

extension ScreenSnapshot {
    @MainActor
    init(_ screen: NSScreen) {
        self.init(
            id: screen.displayUUID,
            frame: screen.frame,
            visibleFrame: screen.visibleFrame,
            safeAreaTop: screen.safeAreaInsets.top,
            auxiliaryTopLeftWidth: screen.auxiliaryTopLeftArea?.width,
            auxiliaryTopRightWidth: screen.auxiliaryTopRightArea?.width
        )
    }
}

/// The three sizes of the one SwiftUI shape inside the fixed panel, smallest first.
enum NotchMode: Int, Comparable {
    case collapsed
    case banner
    case expanded

    static func < (lhs: NotchMode, rhs: NotchMode) -> Bool { lhs.rawValue < rhs.rawValue }
}

@MainActor
@Observable
final class NotchLayout {
    var mode = NotchMode.collapsed {
        didSet { isGrowing = mode > oldValue }
    }
    /// Growing reveals content after the shape; shrinking hides it before the shape moves.
    private(set) var isGrowing = false
    /// The hot key opens and closes the panel without motion: a shortcut pressed many times a
    /// day must not wait on an animation.
    var isKeyboardDriven = false
    var geometry = NotchGeometry.placeholder
    /// Measured by the expanded content so the shape hugs it; the hit rect reads the same value.
    var expandedHeight = NotchGeometry.expandedSize.height

    var isExpanded: Bool { mode == .expanded }
}

/// One display's notch. `NotchPanels` makes one for each display that shows it, places it, and
/// passes the model's events to whichever one they are for.
@MainActor
final class NotchPanelController {
    enum Expansion: Equatable {
        case collapsed
        /// Pending approvals rest here instead of opening the full panel.
        case banner
        case hover
        case hotKey
    }

    private enum HoverIntent {
        case expand
        case collapse
    }

    let panel = NotchPanel()
    let layout = NotchLayout()
    private let model: AppModel
    private(set) var expansion = Expansion.collapsed
    /// Only this panel shows the banner and rests on it, so it does not open on every display.
    private(set) var holdsBanner = false
    /// Called before this panel opens, so another display's open panel can close.
    var onWillExpand: (() -> Void)?
    private var geometry: NotchGeometry?
    private var hoverTask: Task<Void, Never>?
    private var hoverIntent: HoverIntent?
    private var hoverWatchTask: Task<Void, Never>?
    /// Set when a non-hover collapse leaves the pointer on the notch; cleared once it leaves.
    private var hoverSuppressed = false
    private var eventMonitors: [Any] = []
    private var menuObservers: [any NSObjectProtocol] = []
    /// A menu reaches past the panel, so the pointer leaving for it must not close the panel.
    private weak var openMenu: NSMenu?
    private var dragWatchTask: Task<Void, Never>?
    /// The drag pasteboard's count when the button went down; a new drag changes it.
    private var dragCountAtMouseDown = 0

    private static let hoverExpandDelay: Duration = .milliseconds(120)
    private static let hoverCollapseDelay: Duration = .milliseconds(300)
    private static let hoverWatchInterval: Duration = .milliseconds(500)
    private static let dragWatchInterval: Duration = .milliseconds(80)
    private static let dropDeliveryGrace: Duration = .milliseconds(500)
    private static let snapSettleDelay: Duration = .milliseconds(80)
    private static let snapRecheckDelay: Duration = .milliseconds(400)

    init(model: AppModel) {
        self.model = model
        let root = NotchRootView(
            model: model,
            layout: layout,
            onCollapse: { [weak self] in self?.collapse() },
            onOpenApprovals: { [weak self] in self?.expand(.hover) },
            onOpenSessions: { [weak self] in
                self?.expand(.hover)
                model.showSessionsTab()
                model.dismissLimitAlert()
            },
            onShowChanges: { [weak self] sessionId in
                self?.expand(.hover)
                model.showChanges(sessionId: sessionId)
            }
        )
        let hostingView = FirstMouseHostingView(rootView: root)
        hostingView.sizingOptions = []
        panel.contentView = hostingView
        panel.onClickNeedingKey = { [weak self] in self?.pinForConfirmation() }
        installPointerMonitors()
        observeMenus()
    }

    isolated deinit {
        menuObservers.forEach(NotificationCenter.default.removeObserver)
        for monitor in eventMonitors {
            NSEvent.removeMonitor(monitor)
        }
    }

    var isShown: Bool { panel.isVisible }

    func setShown(_ shown: Bool) {
        if shown {
            panel.orderFrontRegardless()
        } else {
            collapse()
            panel.orderOut(nil)
            // pointerMoved skips a hidden panel, so a hover hold would never be released.
            model.setBannerHovered(false)
        }
    }

    func toggleFromHotKey() {
        if expansion == .hotKey {
            collapse(byKeyboard: true)
        } else {
            if !panel.isVisible { panel.orderFrontRegardless() }
            model.hotKeyUses += 1
            expand(.hotKey, byKeyboard: true)
        }
    }

    private func installPointerMonitors() {
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        let global = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved() }
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated { self?.pointerMoved() }
            return event
        }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let globalClick = NSEvent.addGlobalMonitorForEvents(matching: clicks) {
            [weak self] event in
            MainActor.assumeIsolated { self?.clicked(event) }
        }
        let localClick = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            MainActor.assumeIsolated { self?.clicked(event) }
            return event
        }
        eventMonitors = [global, local, globalClick, localClick].compactMap { $0 }
    }

    private func observeMenus() {
        let center = NotificationCenter.default
        menuObservers = [
            center.addObserver(
                forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil
            ) { [weak self] notification in
                nonisolated(unsafe) let menu = notification.object as? NSMenu
                MainActor.assumeIsolated { self?.menuOpened(menu) }
            },
            center.addObserver(
                forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil
            ) { [weak self] notification in
                nonisolated(unsafe) let menu = notification.object as? NSMenu
                MainActor.assumeIsolated { self?.menuClosed(menu) }
            },
        ]
    }

    /// Keeps the first one: a submenu that closes must not count as its parent closing.
    private func menuOpened(_ menu: NSMenu?) {
        if openMenu == nil { openMenu = menu }
    }

    private func menuClosed(_ menu: NSMenu?) {
        guard menu === openMenu else { return }
        openMenu = nil
        // The pointer gets the full delay to come back from where the menu was.
        cancelHover()
    }

    /// A pinned panel ignores the pointer leaving, so a click elsewhere is what dismisses it.
    private func clicked(_ event: NSEvent) {
        if event.type == .leftMouseDown { watchForFileDrag() }
        guard expansion == .hotKey, openMenu == nil, !isPickingOrPreviewing else { return }
        // Where the click landed: the pointer may have moved on by the time this runs.
        let location = event.window?.convertPoint(toScreen: event.locationInWindow)
            ?? event.locationInWindow
        if let rect = visibleRect(), contains(rect, location) { return }
        collapse()
    }

    /// A file drag started anywhere opens the notch on the Shelf tab once it reaches it, so the
    /// files can be dropped there. While another app runs a drag this app gets no mouse events,
    /// so the pointer is polled for as long as the button stays down.
    /// Every mouse-down starts one short poll; it ends when the button comes up.
    private func watchForFileDrag() {
        dragCountAtMouseDown = NSPasteboard(name: .drag).changeCount
        dragWatchTask?.cancel()
        model.endFileDrag()
        dragWatchTask = Task { [weak self] in
            while NSEvent.pressedMouseButtons & 1 != 0 {
                do {
                    try await Task.sleep(for: Self.dragWatchInterval)
                } catch {
                    return
                }
                guard let self else { return }
                // Mouse-moved monitors stay quiet during another app's drag, so the open panel
                // is told here whether the pointer is over it, or it would refuse the drop.
                if !self.openIfFileDragReachedNotch(), self.layout.isExpanded {
                    self.updateMouseCapture()
                }
            }
            // The button can come up just before the drop is delivered, which needs its zone.
            try? await Task.sleep(for: Self.dropDeliveryGrace)
            guard !Task.isCancelled else { return }
            self?.model.endFileDrag()
        }
    }

    private func openIfFileDragReachedNotch() -> Bool {
        guard panel.isVisible, let geometry, model.features.takesFileDrops,
              expansion == .collapsed || expansion == .banner else { return false }
        let pasteboard = NSPasteboard(name: .drag)
        guard pasteboard.changeCount != dragCountAtMouseDown,
              pasteboard.types?.contains(.fileURL) == true,
              contains(collapsedRect(geometry), NSEvent.mouseLocation) else { return false }
        expand(.hover)
        model.beginFileDrag(pasteboard)
        return true
    }

    /// The file picker, the share picker and Quick Look open from the panel and hand back to it,
    /// so clicks in them must not close it.
    private var isPickingOrPreviewing: Bool {
        model.openSharePicker != nil || NSApp.windows.contains {
            $0.isVisible && ($0 is NSOpenPanel || $0 is QLPreviewPanel)
        }
    }

    private var isPointerInside: Bool {
        visibleRect().map { contains($0, NSEvent.mouseLocation) } ?? false
    }

    private func watchHover() {
        var hold = HoverHold(pointerInside: isPointerInside)
        hoverWatchTask = Task { [weak self] in
            while true {
                do {
                    try await Task.sleep(for: Self.hoverWatchInterval)
                } catch {
                    return
                }
                guard let self, self.expansion == .hover else { return }
                if hold.shouldClose(pointerInside: self.isPointerInside) {
                    self.scheduleHover(.collapse)
                }
            }
        }
    }

    /// The rect of the shape the user can currently see, in screen coordinates.
    private func visibleRect() -> NSRect? {
        guard let geometry else { return nil }
        switch layout.mode {
        case .expanded:
            return geometry.visibleRect(width: geometry.expandedWidth, height: layout.expandedHeight)
        case .banner:
            return geometry.visibleRect(
                width: geometry.bannerWidth,
                height: geometry.bannerHeight(isQuestion: model.banner?.isQuestion == true)
            )
        case .collapsed:
            return collapsedRect(geometry)
        }
    }

    /// Also the hover trigger under the banner: hovering the banner body (to reach Allow) must
    /// not open the full panel.
    private func collapsedRect(_ geometry: NotchGeometry) -> NSRect {
        let width = geometry.collapsedWidth(
            for: model.wingActivity, theme: AvatarTheme.stored())
        return geometry.visibleRect(width: width, height: geometry.collapsedHeight)
    }

    private func contains(_ rect: NSRect, _ point: NSPoint) -> Bool {
        geometry.map { $0.hitRect(rect).contains(point) } ?? false
    }

    private func pointerMoved() {
        guard panel.isVisible, let geometry else { return }
        let location = NSEvent.mouseLocation
        updateMouseCapture(at: location)
        switch expansion {
        case .collapsed, .banner:
            if contains(collapsedRect(geometry), location) {
                if !hoverSuppressed { scheduleHover(.expand) }
            } else {
                hoverSuppressed = false
                cancelHover()
            }
        case .hover:
            if let rect = visibleRect(), contains(rect, location) {
                cancelHover()
            } else {
                scheduleHover(.collapse)
            }
        case .hotKey:
            cancelHover()
        }
    }

    private func updateMouseCapture(at location: NSPoint = NSEvent.mouseLocation) {
        let inside = visibleRect().map { contains($0, location) } ?? false
        if holdsBanner { model.setBannerHovered(layout.mode == .banner && inside) }
        if panel.ignoresMouseEvents == inside {
            panel.ignoresMouseEvents = !inside
        }
    }

    private func scheduleHover(_ intent: HoverIntent) {
        guard hoverIntent != intent else { return }
        hoverTask?.cancel()
        hoverIntent = intent
        let delay = intent == .expand ? Self.hoverExpandDelay : Self.hoverCollapseDelay
        hoverTask = Task { [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            self?.fireHover(intent)
        }
    }

    private func cancelHover() {
        hoverTask?.cancel()
        hoverTask = nil
        hoverIntent = nil
    }

    private func fireHover(_ intent: HoverIntent) {
        hoverTask = nil
        hoverIntent = nil
        guard let geometry else { return }
        let location = NSEvent.mouseLocation
        switch intent {
        case .expand:
            guard expansion == .collapsed || expansion == .banner,
                  contains(collapsedRect(geometry), location) else { return }
            expand(.hover)
        case .collapse:
            guard expansion == .hover, openMenu == nil else { return }
            if let rect = visibleRect(), contains(rect, location) { return }
            collapse()
        }
    }

    /// A Cleaner confirmation or a reply being typed must survive the pointer leaving and take
    /// typing, which is what the hot-key expansion already does. A Cleaner request can finish
    /// after the panel closed; its card then waits for the next open instead of taking focus.
    func pinForConfirmation() {
        guard layout.isExpanded, expansion != .hotKey else { return }
        expand(.hotKey)
    }

    func pickerClosed() {
        if expansion == .hotKey {
            panel.makeKeyAndOrderFront(nil)
        } else {
            returnActivation(pickerClosing: true)
        }
    }

    /// The file picker activated ShibaNotch, an accessory app; once the notch closes, the app
    /// the user came from takes keystrokes again instead of nothing.
    /// Waits while another of its windows is up (the picker itself, or Settings); the picker's
    /// close calls this again.
    private func returnActivation(pickerClosing: Bool = false) {
        guard let app = model.appBeforeActivation else { return }
        guard NSApp.isActive else {
            model.appBeforeActivation = nil
            return
        }
        // Another display's notch is always up; it counts only while it holds the keyboard.
        let otherWindowUp = NSApp.windows.contains {
            $0 !== panel && $0.isVisible && !(pickerClosing && $0 is NSOpenPanel)
                && (!($0 is NotchPanel) || $0.isKeyWindow)
        }
        guard !otherWindowUp else { return }
        model.appBeforeActivation = nil
        app.activate()
    }

    /// A deny note or typed answer in the banner needs the keyboard. Only on request, so a
    /// banner that merely appears never takes key status from the user's app.
    func setBannerTyping(_ typing: Bool) {
        guard expansion == .banner else { return }
        panel.allowsKey = typing
        if typing {
            panel.makeKeyAndOrderFront(nil)
        } else if panel.isKeyWindow {
            // Reordering hands key status back to the active app; resignKey() must not be called.
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
    }

    /// An open panel already lists a new approval, so only a collapsed notch changes. A
    /// hover-open already pending on the notch strip stays pending and may still open the panel.
    func bannerArrived() {
        holdsBanner = true
        guard expansion == .collapsed else { return }
        expansion = .banner
        layout.isKeyboardDriven = false
        layout.mode = .banner
        updateMouseCapture()
    }

    func bannerCleared() {
        if expansion == .banner { collapse() }
        holdsBanner = holdsBanner && model.banner != nil
    }

    private func expand(_ reason: Expansion, byKeyboard: Bool = false) {
        layout.isKeyboardDriven = byKeyboard
        cancelHover()
        hoverWatchTask?.cancel()
        if !layout.isExpanded {
            onWillExpand?()
            model.panelWillExpand()
        }
        expansion = reason
        panel.allowsKey = reason == .hotKey
        layout.mode = .expanded
        if reason == .hotKey {
            panel.makeKeyAndOrderFront(nil)
        }
        updateMouseCapture()
        if reason == .hover { watchHover() }
    }

    /// Settles on the banner while approvals wait, so closing the panel never hides them.
    func collapse(byKeyboard: Bool = false) {
        layout.isKeyboardDriven = byKeyboard
        cancelHover()
        hoverWatchTask?.cancel()
        let resting: Expansion = holdsBanner && model.banner != nil ? .banner : .collapsed
        expansion = resting
        model.snapDrag = nil
        model.fileDrop = nil
        model.showsFileActionPage = false
        panel.allowsKey = false
        // Reordering hands key status back to the active app; resignKey() must not be called.
        if panel.isKeyWindow {
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
        layout.mode = resting == .banner ? .banner : .collapsed
        returnActivation()
        // A pointer left on the notch must not re-open it until it leaves and comes back.
        hoverSuppressed = geometry.map {
            contains(collapsedRect($0), NSEvent.mouseLocation)
        } ?? false
        updateMouseCapture()
    }

    func place(_ placed: NotchGeometry) {
        geometry = placed
        if layout.geometry != placed { layout.geometry = placed }
        panel.setFrame(placed.panelFrame(), display: true)
        updateMouseCapture()
    }

    /// A window's title bar is being dragged. Reaching the closed notch opens it on the snap
    /// layouts; from then on the part under the pointer is lit.
    func windowDragMoved(to point: CGPoint) {
        guard panel.isVisible, let geometry else { return }
        if model.snapDrag == nil {
            guard expansion == .collapsed || expansion == .banner,
                  contains(collapsedRect(geometry), point) else { return }
            expand(.hover)
            model.snapDrag = SnapDrag()
        }
        let hovered = snapSlot(at: point)
        if model.snapDrag?.hovered != hovered { model.snapDrag?.hovered = hovered }
    }

    /// The window was let go. Over a part, it takes that part of this display; the notch
    /// closes either way. The window server finishes its own move first, so the frame is set
    /// a moment later.
    func windowDropped(at point: CGPoint, window: DraggedWindow) {
        guard model.snapDrag != nil else { return }
        let slot = snapSlot(at: point)
        model.snapDrag = nil
        collapse()
        guard let slot, let visible = panel.screen?.visibleFrame else { return }
        let frame = slot.frame(in: visible)
        Task {
            try? await Task.sleep(for: Self.snapSettleDelay)
            window.place(in: frame)
            // macOS's own edge tiling can act on the same drop after this; one more try then.
            try? await Task.sleep(for: Self.snapRecheckDelay)
            if !window.isPlaced(at: frame) { window.place(in: frame) }
        }
    }

    /// The closed notch, or the open panel while it shows the snap page.
    func isNearNotch(_ point: CGPoint) -> Bool {
        guard panel.isVisible, let geometry else { return false }
        if contains(collapsedRect(geometry), point) { return true }
        return model.snapDrag != nil && (visibleRect().map { contains($0, point) } ?? false)
    }

    private func snapSlot(at point: CGPoint) -> SnapSlot? {
        guard let content = panel.contentView else { return nil }
        let inWindow = panel.convertPoint(fromScreen: point)
        let flipped = CGPoint(x: inWindow.x, y: content.bounds.height - inWindow.y)
        return model.snapSlotFrames.first { $0.value.contains(flipped) }?.key
    }

    /// Its display went away, or the picker no longer shows a notch there.
    func close() {
        collapse()
        holdsBanner = false
        panel.orderOut(nil)
    }
}
