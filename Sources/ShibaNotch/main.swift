import AppKit
import NotchCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel?
    private var panel: NotchPanels?
    private var statusItem: StatusItemController?
    private var hotKey: HotKey?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            await InstanceTakeover.quitOtherCopies()
            launch()
        }
    }

    private func launch() {
        let model = AppModel()
        do {
            try model.start()
        } catch {
            failLaunch(error)
            return
        }
        model.chat.pruneAttachments()
        let panel = NotchPanels(model: model)
        do {
            hotKey = try HotKey { [weak panel] in panel?.toggleFromHotKey() }
        } catch {
            model.reportHotKeyFailure(error)
        }
        self.model = model
        self.panel = panel
        statusItem = StatusItemController(model: model, panel: panel)
        model.welcomeOnFirstOpen()
        model.startUpdates()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        // Exit can beat the passthrough replies out; notch-hook.sh maps a dropped reply to {}.
        Task {
            await model.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func failLaunch(_ error: any Error) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "ShibaNotch could not start its hook server"
        var details = "\(error)\n\nSocket: \(NotchPaths.socketURL.path)"
        if case HookServerError.anotherInstanceRunning = error {
            details += "\nSomething still holds it after ShibaNotch asked older copies to quit."
                + " Quit that program and open ShibaNotch again."
        }
        alert.informativeText = details
        NSApp.activate()
        alert.runModal()
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
#if DEBUG
// Before AppDelegate: the shot run must not quit the installed copy or take its socket.
if let index = CommandLine.arguments.firstIndex(of: ReadmeShots.flag) {
    guard CommandLine.arguments.indices.contains(index + 1) else {
        FileHandle.standardError.write(Data("usage: ShibaNotch \(ReadmeShots.flag) <dir>\n".utf8))
        exit(2)
    }
    app.setActivationPolicy(.accessory)
    ReadmeShots.run(outputDirectory: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
    exit(0)
}
if let index = CommandLine.arguments.firstIndex(of: ChatShots.flag) {
    guard CommandLine.arguments.indices.contains(index + 1) else {
        FileHandle.standardError.write(Data("usage: ShibaNotch \(ChatShots.flag) <dir>\n".utf8))
        exit(2)
    }
    app.setActivationPolicy(.accessory)
    ChatShots.run(outputDirectory: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
    exit(0)
}
if let index = CommandLine.arguments.firstIndex(of: PillShots.flag),
   CommandLine.arguments.indices.contains(index + 1) {
    app.setActivationPolicy(.accessory)
    PillShots.run(outputDirectory: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
    exit(0)
}
if let index = CommandLine.arguments.firstIndex(of: AgentsShots.flag),
   CommandLine.arguments.indices.contains(index + 1) {
    app.setActivationPolicy(.accessory)
    AgentsShots.run(outputDirectory: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
    exit(0)
}
if let index = CommandLine.arguments.firstIndex(of: PerfProbe.flag) {
    let arguments = CommandLine.arguments.dropFirst(index + 1)
    guard let scene = arguments.first, let seconds = arguments.dropFirst().first.flatMap(Double.init)
    else {
        FileHandle.standardError.write(
            Data("usage: ShibaNotch \(PerfProbe.flag) <scene> <seconds>\n".utf8))
        exit(2)
    }
    app.setActivationPolicy(.accessory)
    PerfProbe.run(scene: scene, seconds: seconds)
    exit(0)
}
if let index = CommandLine.arguments.firstIndex(of: PerfReplay.flag) {
    let arguments = Array(CommandLine.arguments.dropFirst(index + 1))
    guard arguments.count >= 2 else {
        FileHandle.standardError.write(
            Data("usage: ShibaNotch \(PerfReplay.flag) closed|open <socket>\n".utf8))
        exit(2)
    }
    app.setActivationPolicy(.accessory)
    PerfReplay.run(mode: arguments[0], socketURL: URL(fileURLWithPath: arguments[1]))
    exit(0)
}
#endif
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
