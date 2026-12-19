import Foundation

/// User config read from `~/.config/shiba-notch/config.json`. Every field is optional in the file.
public struct NotchConfig: Codable, Sendable, Equatable {
    /// `owner/name` repos whose open PRs are listed in addition to the user's own.
    public var watchedRepos: [String]
    public var prRefreshSeconds: Int
    /// How long the hook waits for a notch click before Claude Code shows its own prompt.
    public var approvalWindowSeconds: Int

    public static let `default` = NotchConfig(watchedRepos: [], prRefreshSeconds: 180, approvalWindowSeconds: 30)

    public init(watchedRepos: [String], prRefreshSeconds: Int, approvalWindowSeconds: Int) {
        self.watchedRepos = watchedRepos
        self.prRefreshSeconds = prRefreshSeconds
        self.approvalWindowSeconds = approvalWindowSeconds
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = NotchConfig.default
        watchedRepos = try container.decodeIfPresent([String].self, forKey: .watchedRepos) ?? fallback.watchedRepos
        prRefreshSeconds = try container.decodeIfPresent(Int.self, forKey: .prRefreshSeconds)
            ?? fallback.prRefreshSeconds
        approvalWindowSeconds = try container.decodeIfPresent(Int.self, forKey: .approvalWindowSeconds)
            ?? fallback.approvalWindowSeconds
    }

    public static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/shiba-notch/config.json")
    }

    /// Missing file means defaults; a file that exists but does not parse is an error the UI shows.
    public static func load(from url: URL = fileURL) throws -> NotchConfig {
        guard FileManager.default.fileExists(atPath: url.path) else { return .default }
        return try JSONDecoder().decode(NotchConfig.self, from: Data(contentsOf: url))
    }
}

public enum NotchPaths {
    /// Unix socket the hook script talks to; must match `hooks/notch-hook.sh`.
    public static var socketURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ShibaNotch/notch.sock")
    }

    /// Private copies of images sent in replies; see `ReplyAttachmentStore`.
    public static var attachmentsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ShibaNotch/Attachments")
    }

    /// The files on the shelf, saved as references; see `ShelfStore`.
    public static var shelfURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ShibaNotch/Shelf.json")
    }
}
