#if DEBUG
import AppKit
import NotchCore
import SwiftUI

/// Renders the README images from the real panel views fed made-up `acme/*` sessions, so no
/// screenshot ever shows a real session. Run through `scripts/readme-shots.sh`; it never opens
/// the hook socket and never quits a running ShibaNotch.
@MainActor
enum ReadmeShots {
    static let flag = "--readme-shots"

    static func run(outputDirectory: URL) {
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
            for scene in ShotScene.allCases {
                let url = outputDirectory.appendingPathComponent("\(scene.rawValue).png")
                try capture(scene.view, size: scene.canvasSize).write(to: url)
                print("wrote \(url.path)")
            }
            let chat = outputDirectory.appendingPathComponent("panel-chat.png")
            let chatSize = CGSize(width: 960, height: 372)
            let chatView = try ChatShotScene.finished.view(storeIn: outputDirectory, size: chatSize)
            try capture(chatView, size: chatSize).write(to: chat)
            print("wrote \(chat.path)")
            let frames = outputDirectory.appendingPathComponent("sprite-frames")
            try SpriteFrames.write(to: frames)
            print("wrote sprite frames to \(frames.path)")
        } catch {
            FileHandle.standardError.write(Data("readme-shots failed: \(error)\n".utf8))
            exit(1)
        }
    }

    /// Hosts the view in an invisible window on the main screen, so it lays out at the
    /// screen's 2x scale and its measured heights and springs settle before the capture.
    static func capture(_ view: some View, size: CGSize) throws -> Data {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            throw ShotError.noBitmap(size)
        }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw ShotError.noPNG(size)
        }
        return png
    }
}

enum ShotError: Error {
    case noBitmap(CGSize)
    case noPNG(CGSize)
}

@MainActor
enum ShotScene: String, CaseIterable {
    case agents = "panel-agents"
    case inbox = "panel-inbox"
    case prs = "panel-prs"
    case simulator = "panel-simulator"
    case shelf = "panel-shelf"
    case approval = "banner-approval"
    case finished = "banner-finished"
    case simulatorShutdown = "banner-simulator-shutdown"
    case wings = "notch-wings"

    /// Each height leaves a 32pt strip of wallpaper under the notch's measured bottom edge.
    var canvasSize: CGSize {
        switch self {
        case .agents: CGSize(width: 960, height: 422)
        case .inbox: CGSize(width: 960, height: 404)
        case .prs: CGSize(width: 960, height: 345)
        case .simulator: CGSize(width: 960, height: 640)
        case .shelf: CGSize(width: 960, height: 520)
        case .approval, .finished, .simulatorShutdown: CGSize(width: 760, height: 120)
        case .wings: CGSize(width: 760, height: 72)
        }
    }

    var view: some View {
        ShotBackdrop(size: canvasSize) { notchView() }
    }

    /// The staged notch alone, without the made-up desktop behind it.
    /// `simulator` replaces the staged Simulator tab, as the perf probe's live scene does.
    func notchView(
        geometry: NotchGeometry = .placeholder, simulator: SimulatorModel? = nil
    ) -> some View {
        let model = AppModel()
        let now = Date()
        model.stage(StagedFixtures.state(for: self, now: now), now: now)
        let layout = NotchLayout()
        switch self {
        case .agents: model.panelTab = .sessions
        case .inbox: model.panelTab = .inbox
        case .prs: model.panelTab = .prs
        case .simulator:
            model.panelTab = .device
            model.simulator = simulator ?? SimulatorShot.model()
        case .shelf:
            model.panelTab = .shelf
            ShelfShot.stage(model, now: now)
        case .simulatorShutdown:
            model.simulatorOffer = SimulatorShutdownOffer(
                booted: [SimDevice(
                    udid: "SHOT", name: "iPhone 17 Pro", runtime: "iOS 26.5", isBooted: true)],
                now: now)
        case .approval, .finished, .wings: break
        }
        layout.mode = mode
        layout.geometry = geometry
        return NotchRootView(
            model: model, layout: layout, onCollapse: {}, onOpenApprovals: {},
            onShowChanges: { _ in })
            .frame(
                width: layout.geometry.panelFrame().width,
                height: layout.geometry.panelFrame().height)
    }

    private var mode: NotchMode {
        switch self {
        case .agents, .inbox, .prs, .simulator, .shelf: .expanded
        case .approval, .finished, .simulatorShutdown: .banner
        case .wings: .collapsed
        }
    }
}

/// Five made-up files gathered from different folders, one of them selected. None is on disk:
/// their sizes and kinds are staged, and the icons come from their extensions.
enum ShelfShot {
    static func stage(_ model: AppModel, now: Date) {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let files: [(String, String, Int64)] = [
            ("Desktop/hero-final@2x.png", "PNG image", 2_400_000),
            ("Downloads/Brand guidelines v3.pdf", "PDF document", 8_100_000),
            ("Movies/onboarding-flow.mov", "QuickTime movie", 41_000_000),
            ("Work/acme/assets/icon-set.zip", "ZIP archive", 3_200_000),
            ("Documents/notes/copy-deck.txt", "Plain Text", 12_000),
        ]
        model.shelfStore = ShelfStore(
            fileURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("ShibaNotch-shot-\(UUID().uuidString)/Shelf.json"))
        var shelf = Shelf()
        let items = shelf.add(
            files.map { URL(fileURLWithPath: "\(home)/\($0.0)") },
            now: now.addingTimeInterval(-600))
        for (item, file) in zip(items, files) {
            model.stagedShelfFacts[item.id] = ShelfFileFacts(
                exists: true, kind: file.1, size: file.2)
        }
        model.shelf = shelf
        if items.count > 2 { model.shelfSelection = [items[0].id, items[2].id] }
    }
}

/// A made-up desktop: a soft gradient wallpaper and a menu bar, with the notch centered on
/// top. The outer corners are rounded and transparent, so the image sits well on GitHub's
/// light and dark themes alike.
enum ShotTone {
    case sunset
    case light
    case dark
}

struct ShotBackdrop<Notch: View>: View {
    let size: CGSize
    var tone = ShotTone.sunset
    var menuBarHeight = NotchGeometry.placeholder.notchSize.height
    @ViewBuilder let notch: Notch

    var body: some View {
        ZStack(alignment: .top) {
            wallpaper
            menuBar
            notch
                .frame(width: size.width, alignment: .top)
                .shadow(color: .black.opacity(tone == .sunset ? 0.28 : 0), radius: 24, y: 10)
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    @ViewBuilder private var wallpaper: some View {
        switch tone {
        case .sunset: sunset
        case .light:
            LinearGradient(
                colors: [Color(white: 0.96), Color(red: 0.84, green: 0.89, blue: 0.97)],
                startPoint: .top, endPoint: .bottom)
        case .dark:
            LinearGradient(
                colors: [Color(white: 0.16), Color(red: 0.08, green: 0.09, blue: 0.16)],
                startPoint: .top, endPoint: .bottom)
        }
    }

    private var sunset: some View {
        MeshGradient(
            width: 3,
            height: 3,
            points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.5], [0.62, 0.42], [1, 0.5],
                [0, 1], [0.5, 1], [1, 1],
            ],
            colors: [
                Color(red: 0.98, green: 0.62, blue: 0.36),
                Color(red: 0.95, green: 0.45, blue: 0.42),
                Color(red: 0.55, green: 0.36, blue: 0.78),
                Color(red: 0.99, green: 0.78, blue: 0.52),
                Color(red: 0.90, green: 0.50, blue: 0.55),
                Color(red: 0.40, green: 0.38, blue: 0.82),
                Color(red: 0.99, green: 0.88, blue: 0.70),
                Color(red: 0.72, green: 0.60, blue: 0.86),
                Color(red: 0.30, green: 0.42, blue: 0.86),
            ]
        )
    }

    private var menuBar: some View {
        HStack(spacing: 18) {
            Image(systemName: "apple.logo").font(.system(size: 14, weight: .medium))
            Text("Claude").font(.system(size: 13, weight: .bold))
            ForEach(["File", "Edit", "View", "Window"], id: \.self) { item in
                Text(item).font(.system(size: 13, weight: .medium))
            }
            Spacer()
            ForEach(["pawprint.fill", "wifi", "battery.75percent"], id: \.self) { symbol in
                Image(systemName: symbol).font(.system(size: 13, weight: .medium))
            }
            Text("Fri 18 Dec  9:41")
                .font(.system(size: 13, weight: .medium).monospacedDigit())
                .fixedSize()
        }
        .foregroundStyle(tone == .light ? Color.black.opacity(0.85) : .white)
        .padding(.horizontal, 18)
        .frame(height: menuBarHeight)
        .background(menuBarFill)
        .shadow(color: .black.opacity(0.15), radius: 6)
    }
}

extension ShotBackdrop {
    private var menuBarFill: Color {
        switch tone {
        case .sunset: Color.black.opacity(0.18)
        case .light: Color.white.opacity(0.55)
        case .dark: Color.black.opacity(0.45)
        }
    }
}

/// Every frame of every sprite as its own PNG at 8 device pixels per art pixel on a clear
/// background; `scripts/readme-shots.sh` stitches them into GIFs.
enum SpriteFrames {
    private static let scale = 8

    static func write(to directory: URL) throws {
        for sprite in PixelSprite.all {
            let folder = directory.appendingPathComponent(sprite.name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for index in sprite.frames.indices {
                let name = String(format: "%03d.png", index)
                try png(sprite, frame: index).write(to: folder.appendingPathComponent(name))
            }
            let fps = String(format: "%g", sprite.fps)
            try Data(fps.utf8).write(to: folder.appendingPathComponent("fps"))
        }
    }

    private static func png(_ sprite: PixelSprite, frame index: Int) throws -> Data {
        guard
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: sprite.width * scale,
                pixelsHigh: sprite.height * scale,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        else { throw ShotError.noBitmap(CGSize(width: sprite.width, height: sprite.height)) }
        for (y, row) in sprite.frames[index].enumerated() {
            for (x, key) in row.enumerated() {
                guard key != PixelSprite.transparent, let color = sprite.palette[key] else {
                    continue
                }
                fill(bitmap, x: x, y: y, with: color)
            }
        }
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw ShotError.noPNG(CGSize(width: sprite.width, height: sprite.height))
        }
        return data
    }

    private static func fill(_ bitmap: NSBitmapImageRep, x: Int, y: Int, with color: PixelColor) {
        var pixel = [Int(color.red), Int(color.green), Int(color.blue), 255]
        for dy in 0..<scale {
            for dx in 0..<scale {
                bitmap.setPixel(&pixel, atX: x * scale + dx, y: y * scale + dy)
            }
        }
    }
}
#endif
