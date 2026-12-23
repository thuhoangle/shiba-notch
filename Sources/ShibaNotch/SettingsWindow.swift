import AppKit
import NotchCore
import SwiftUI

/// One reusable Settings window. The app is an accessory with no Dock icon, so showing it must
/// also activate the app, or the window opens behind whatever is in front.
@MainActor
final class SettingsWindowController {
    private let model: AppModel
    private let selection = SettingsSelection()
    private var window: NSWindow?

    init(model: AppModel) {
        self.model = model
    }

    func show(tab: SettingsTab = .general) {
        selection.tab = tab
        let window = window ?? Self.makeWindow(model: model, selection: selection)
        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    static func makeWindow(model: AppModel, selection: SettingsSelection) -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(
            rootView: SettingsView(model: model, selection: selection)
        ))
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        // Hidden because the sidebar already names the page; VoiceOver still reads it.
        window.title = "ShibaNotch Settings"
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }
}

enum SettingsTab: String, CaseIterable {
    case general
    case features
    case appearance
    case agents
    case whatsNew

    var title: String {
        switch self {
        case .general: "General"
        case .features: "Features"
        case .appearance: "Appearance"
        case .agents: "Agents"
        case .whatsNew: "What's new"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .features: "square.grid.2x2"
        case .appearance: "paintpalette"
        case .agents: "terminal"
        case .whatsNew: "sparkles"
        }
    }
}

@MainActor
@Observable
final class SettingsSelection {
    var tab: SettingsTab = .general
}

struct SettingsView: View {
    static let size = CGSize(width: 720, height: 560)

    let model: AppModel
    let selection: SettingsSelection

    var body: some View {
        NavigationSplitView {
            List(SettingsTab.allCases, id: \.self, selection: sidebarSelection) { tab in
                Label(tab.title, systemImage: tab.symbol)
            }
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewColumnWidth(min: 160, ideal: 160, max: 160)
        } detail: {
            page
                // A toolbar of SwiftUI's own runs the sidebar up behind the traffic lights. An
                // NSToolbar does too, but taller, with a line under it.
                .toolbar { ToolbarSpacer(.flexible) }
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    /// A click on the sidebar's empty space clears a List's selection; the open page stays.
    private var sidebarSelection: Binding<SettingsTab?> {
        Binding(
            get: { selection.tab },
            set: { if let tab = $0 { selection.tab = tab } }
        )
    }

    @ViewBuilder
    private var page: some View {
        switch selection.tab {
        case .general: GeneralSettingsView(model: model)
        case .features: FeaturesSettingsView(model: model)
        case .appearance: AppearanceSettingsView()
        case .agents: AgentsSettingsView(model: model)
        case .whatsNew: WhatsNewSettingsView()
        }
    }
}

/// Put behind a row, gives the scroll view around it the thin overlay scroller even when System
/// Settings always shows scroll bars, which are wide.
struct ThinScroller: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { ScrollerStyler() }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class ScrollerStyler: NSView {
        private var styleObservation: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // AppKit puts the system's style back when that setting changes.
            styleObservation = enclosingScrollView?.observe(
                \.scrollerStyle, options: .initial
            ) { scrollView, _ in
                MainActor.assumeIsolated {
                    guard scrollView.scrollerStyle != .overlay else { return }
                    scrollView.scrollerStyle = .overlay
                }
            }
            enclosingScrollView?.verticalScroller?.controlSize = .small
        }
    }
}

@MainActor
enum ConfigFolder {
    static func open(_ folder: URL = NotchConfig.fileURL.deletingLastPathComponent()) {
        do {
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        } catch {
            showError("Could not create \(folder.path)", error)
            return
        }
        if !NSWorkspace.shared.open(folder) {
            showError("Could not open \(folder.path)", nil)
        }
    }

    private static func showError(_ message: String, _ error: (any Error)?) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = error?.localizedDescription ?? "Finder refused to open the folder."
        NSApp.activate()
        alert.runModal()
    }
}
