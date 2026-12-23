import AppKit
import NotchCore

/// Every notch the display picker asks for: one panel, or one on each attached display. The
/// model talks to this as if there were one panel. A banner and the hot key go to the display
/// the pointer is on, and only one panel is open at a time.
@MainActor
final class NotchPanels {
    private let model: AppModel
    private var controllers: [NotchPanelController] = []
    private var placements: [NotchPlacement] = []
    private(set) var isShown = true
    private var observers: [any NSObjectProtocol] = []
    private var spaceObserver: (any NSObjectProtocol)?
    private var shownChoice = UserDefaults.standard.string(forKey: NotchGeometry.displayKey)
    /// One for every display: a window drag is captured once, then sent to the notch under it.
    private let windowDrags = WindowDragWatcher()

    init(model: AppModel) {
        self.model = model
        model.onNewBanner = { [weak self] in self?.bannerArrived() }
        model.onBannerCleared = { [weak self] in self?.controllers.forEach { $0.bannerCleared() } }
        model.isPanelExpanded = { [weak self] in
            self?.controllers.contains { $0.layout.isExpanded } ?? false
        }
        model.onFocused = { [weak self] in self?.controllers.forEach { $0.collapse() } }
        model.cleaner.onPin = { [weak self] in self?.pinForConfirmation() }
        model.onPinForTyping = { [weak self] in self?.pinForConfirmation() }
        model.onPickerClosed = { [weak self] in self?.pickerClosed() }
        model.onBannerTyping = { [weak self] typing in
            self?.controllers.forEach { $0.setBannerTyping(typing) }
        }
        model.onSnapZonesChanged = { [weak self] on in self?.windowDrags.setRunning(on) }
        windowDrags.onDrag = { [weak self] point in self?.windowDragMoved(to: point) }
        windowDrags.onDrop = { [weak self] point, window in
            self?.controller(at: point)?.windowDropped(at: point, window: window)
        }
        windowDrags.isNearNotch = { [weak self] point in
            self?.controller(at: point)?.isNearNotch(point) ?? false
        }
        windowDrags.setRunning(model.features.isOn(.snapZones))
        observeScreens()
        refresh()
    }

    private func controller(at point: CGPoint) -> NotchPanelController? {
        NotchPlacement.index(at: point, in: placements).map { controllers[$0] }
    }

    /// A drag that moves to another display leaves the snap page of the one it came from.
    private func windowDragMoved(to point: CGPoint) {
        let target = controller(at: point)
        for controller in controllers where controller !== target && model.snapDrag != nil {
            if controller.layout.isExpanded { controller.collapse() }
        }
        target?.windowDragMoved(to: point)
    }

    isolated deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        if let spaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver)
        }
    }

    func setShown(_ shown: Bool) {
        isShown = shown
        if shown { refresh() }
        controllers.forEach { $0.setShown(shown) }
    }

    func toggleFromHotKey() {
        if !isShown { setShown(true) }
        let pinned = controllers.first { $0.expansion == .hotKey }
        (pinned ?? underPointer)?.toggleFromHotKey()
    }

    private var underPointer: NotchPanelController? {
        NotchPlacement.index(at: NSEvent.mouseLocation, in: placements).map { controllers[$0] }
    }

    private func observeScreens() {
        let center = NotificationCenter.default
        observers = [
            center.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            },
            center.addObserver(
                forName: UserDefaults.didChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.displayChoiceChanged() }
            },
        ]
        // Entering or leaving a full-screen space hides or shows the menu bar without always
        // posting a screen-parameters change.
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    /// Every write to UserDefaults posts the change, so only a new display choice moves panels.
    private func displayChoiceChanged() {
        let chosen = UserDefaults.standard.string(forKey: NotchGeometry.displayKey)
        guard chosen != shownChoice else { return }
        shownChoice = chosen
        refresh()
    }

    /// Panels are matched to displays by position, so a display that stays keeps its panel.
    private func refresh() {
        placements = NotchPlacement.current()
        var lostBanner = false
        while controllers.count > placements.count {
            let removed = controllers.removeLast()
            lostBanner = lostBanner || removed.holdsBanner
            removed.close()
        }
        while controllers.count < placements.count {
            controllers.append(makeController())
        }
        for (controller, placement) in zip(controllers, placements) {
            controller.place(placement.geometry)
            if isShown, !controller.isShown { controller.setShown(true) }
        }
        if lostBanner, model.banner != nil { bannerArrived() }
    }

    private func makeController() -> NotchPanelController {
        let controller = NotchPanelController(model: model)
        controller.onWillExpand = { [weak self, weak controller] in
            self?.controllers
                .filter { $0 !== controller && $0.layout.isExpanded }
                .forEach { $0.collapse() }
        }
        return controller
    }

    /// A banner stays on the display that already shows one, so a second approval does not jump
    /// to another display while the first is being read.
    private func bannerArrived() {
        (controllers.first(where: \.holdsBanner) ?? underPointer)?.bannerArrived()
    }

    private func pinForConfirmation() {
        controllers.forEach { $0.pinForConfirmation() }
    }

    /// The pinned panel takes the keyboard back; with none pinned, one panel hands activation
    /// back to the app the user came from.
    private func pickerClosed() {
        let pinned = controllers.first { $0.expansion == .hotKey }
        (pinned ?? controllers.first)?.pickerClosed()
    }
}
