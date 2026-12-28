import Foundation

public enum CacheSafety: String, Sendable, Equatable {
    case safe
    case review
    /// Listed so the user sees why it is left alone; no action exists for it.
    case neverTouch
}

/// A tool-owned store is cleaned by its own tool, which knows what is still referenced.
public struct CleanCommand: Sendable, Equatable {
    public let candidates: [String]
    public let arguments: [String]

    public init(candidates: [String], arguments: [String]) {
        self.candidates = candidates
        self.arguments = arguments
    }

    public var tool: String {
        candidates.first.map { ($0 as NSString).lastPathComponent } ?? "?"
    }

    public var display: String {
        ([tool] + arguments).joined(separator: " ")
    }
}

public enum CacheAction: Sendable, Equatable {
    case trashContents
    case command(CleanCommand)
    case reportOnly
}

public struct CacheEntry: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    /// Measured with du; nil for an entry without one folder (unavailable simulators).
    public let path: String?
    public let safety: CacheSafety
    public let action: CacheAction
    public let note: String

    public init(
        id: String, title: String, path: String?, safety: CacheSafety, action: CacheAction,
        note: String
    ) {
        self.id = id
        self.title = title
        self.path = path
        self.safety = safety
        self.action = action
        self.note = note
    }
}

public enum CacheCatalog {
    static let brew = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]

    static func pnpm(home: String) -> [String] {
        ["/opt/homebrew/bin/pnpm", "\(home)/Library/pnpm/pnpm", "/usr/local/bin/pnpm"]
    }

    public static func entries(home: String) -> [CacheEntry] {
        let dev = "\(home)/Library/Developer"
        return [
            CacheEntry(
                id: "derived-data", title: "Xcode DerivedData", path: "\(dev)/Xcode/DerivedData",
                safety: .safe, action: .trashContents, note: "Rebuilt on the next Xcode build"),
            CacheEntry(
                id: "simulators-unavailable", title: "Unavailable simulators", path: nil,
                safety: .safe,
                action: .command(CleanCommand(
                    candidates: ["/usr/bin/xcrun"],
                    arguments: ["simctl", "delete", "unavailable"])),
                note: "Only devices whose runtime is gone"),
            CacheEntry(
                id: "simulator-caches", title: "Simulator caches",
                path: "\(dev)/CoreSimulator/Caches", safety: .safe, action: .trashContents,
                note: "Rebuilt when a simulator boots"),
            CacheEntry(
                id: "device-support", title: "iOS DeviceSupport",
                path: "\(dev)/Xcode/iOS DeviceSupport", safety: .review, action: .trashContents,
                note: "Copied again on device connect"),
            CacheEntry(
                id: "cocoapods", title: "CocoaPods cache",
                path: "\(home)/Library/Caches/CocoaPods",
                safety: .safe, action: .trashContents, note: "Refilled on the next pod install"),
            CacheEntry(
                id: "gradle", title: "Gradle caches", path: "\(home)/.gradle/caches",
                safety: .review, action: .trashContents, note: "Downloaded again on next build"),
            CacheEntry(
                id: "pnpm-store", title: "pnpm store", path: "\(home)/Library/pnpm/store",
                safety: .safe,
                action: .command(CleanCommand(
                    candidates: pnpm(home: home), arguments: ["store", "prune"])),
                note: "Prunes packages no project references"),
            CacheEntry(
                id: "bun-cache", title: "bun cache", path: "\(home)/.bun/install/cache",
                safety: .safe, action: .trashContents, note: "Refilled on the next bun install"),
            CacheEntry(
                id: "npm-cache", title: "npm cache", path: "\(home)/.npm/_cacache",
                safety: .safe, action: .trashContents, note: "Refilled on the next npm install"),
            CacheEntry(
                id: "yarn-cache", title: "Yarn cache", path: "\(home)/Library/Caches/Yarn",
                safety: .safe, action: .trashContents, note: "Refilled on the next yarn install"),
            CacheEntry(
                id: "playwright", title: "Playwright browsers",
                path: "\(home)/Library/Caches/ms-playwright", safety: .review,
                action: .trashContents, note: "The next test run downloads them again"),
            CacheEntry(
                id: "homebrew", title: "Homebrew cache", path: "\(home)/Library/Caches/Homebrew",
                safety: .safe,
                action: .command(CleanCommand(
                    candidates: brew, arguments: ["cleanup", "--prune=all"])),
                note: "Old downloads and versions"),
            CacheEntry(
                id: "android-images", title: "Android system images",
                path: "\(home)/Library/Android/sdk/system-images", safety: .review,
                action: .reportOnly, note: "Report only for now"),
            CacheEntry(
                id: "coresimulator", title: "CoreSimulator devices",
                path: "\(dev)/CoreSimulator/Devices",
                safety: .review, action: .reportOnly, note: "Per-device delete comes later"),
        ] + protectedPaths(home: home).map { protected in
            CacheEntry(
                id: "protected-\(protected.title)", title: protected.title, path: protected.path,
                safety: .neverTouch, action: .reportOnly, note: protected.reason)
        }
    }

    public struct ProtectedPath: Sendable, Equatable {
        public let title: String
        public let path: String
        public let reason: String
    }

    public static func protectedPaths(home: String) -> [ProtectedPath] {
        [
            ProtectedPath(title: "~/.expo", path: "\(home)/.expo", reason: "Holds the Expo login"),
            ProtectedPath(
                title: "Hugging Face", path: "\(home)/.cache/huggingface",
                reason: "Whisper model in use"),
            ProtectedPath(
                title: "Xcode Archives", path: "\(home)/Library/Developer/Xcode/Archives",
                reason: "Shipped builds and their symbols"),
        ]
    }

    /// The protected path that trashing `path` would take with it: one that `path` is, sits
    /// under, or contains. Both sides are compared with symlinks resolved.
    public static func protectedConflict(
        for path: String, home: String, fileSystem: any FileSystem
    ) -> ProtectedPath? {
        let target = normalized(fileSystem.resolvingSymlinks(path))
        return protectedPaths(home: home).first { protected in
            let guarded = normalized(fileSystem.resolvingSymlinks(protected.path))
            return isSameOrInside(target, guarded) || isSameOrInside(guarded, target)
        }
    }

    static func isSameOrInside(_ path: String, _ ancestor: String) -> Bool {
        path == ancestor || ancestor == "/" || path.hasPrefix(ancestor + "/")
    }

    static func normalized(_ path: String) -> String {
        let standardized = (path as NSString).standardizingPath
        return standardized.isEmpty ? "/" : standardized
    }
}
