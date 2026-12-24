import Foundation

/// A part of the notch the user can turn off in Settings → Features. Inbox and Sessions are
/// not here: approvals are answered in Inbox, and Sessions is where the panel falls back to.
public enum NotchFeature: String, CaseIterable, Sendable {
    case prs
    case chat
    case shelf
    case cleaner
    case simulator
    case fileActions
    case snapZones

    public var title: String {
        switch self {
        case .prs: "PRs"
        case .chat: "Chat"
        case .shelf: "Shelf"
        case .cleaner: "Cleaner"
        case .simulator: "Simulator"
        case .fileActions: "File actions"
        case .snapZones: "Snap zones"
        }
    }

    public var detail: String {
        switch self {
        case .prs: "Your open pull requests and their checks. Failing CI still reaches Inbox."
        case .chat: "Ask Claude or Codex a question from the notch."
        case .shelf: "Keep files dragged onto the notch for later."
        case .cleaner: "Size and clear developer caches and finished worktrees."
        case .simulator: "Mirror, record and drive iOS simulators."
        case .fileActions:
            "Drop an image on the notch to convert, resize, compress, cut out, read text "
                + "from or turn into a PDF."
        case .snapZones:
            "Drag a window to the notch and drop it on a layout. Needs Accessibility access."
        }
    }

    /// Nil for PRs: the app draws the PRs tab's own git-merge glyph, which SF Symbols lacks.
    public var symbol: String? {
        switch self {
        case .prs: nil
        case .chat: "bubble.left.and.text.bubble.right"
        case .shelf: "tray"
        case .cleaner: "internaldrive"
        case .simulator: "iphone"
        case .fileActions: "wand.and.sparkles"
        case .snapZones: "rectangle.split.2x1"
        }
    }

    /// Snap zones moves other apps' windows, which needs a permission, so it starts off.
    public var isOnByDefault: Bool { self != .snapZones }
}

/// Which features the user turned on or off. Only explicit choices are stored, so a feature
/// added later starts at its default.
public struct FeatureVisibility: Equatable, Sendable {
    public static let defaultsKey = "featureChoices"

    public private(set) var choices: [NotchFeature: Bool]

    public init(choices: [NotchFeature: Bool] = [:]) {
        self.choices = choices
    }

    /// Unknown keys and non-Bool values from an older or newer build are ignored.
    public init(stored: [String: Any]?) {
        var choices: [NotchFeature: Bool] = [:]
        for (key, value) in stored ?? [:] {
            if let feature = NotchFeature(rawValue: key), let isOn = value as? Bool {
                choices[feature] = isOn
            }
        }
        self.init(choices: choices)
    }

    public var stored: [String: Bool] {
        Dictionary(uniqueKeysWithValues: choices.map { ($0.key.rawValue, $0.value) })
    }

    public func isOn(_ feature: NotchFeature) -> Bool {
        choices[feature] ?? feature.isOnByDefault
    }

    public mutating func set(_ feature: NotchFeature, on: Bool) {
        choices[feature] = on
    }

    /// Files dragged to the notch have somewhere to go.
    public var takesFileDrops: Bool { isOn(.shelf) || isOn(.fileActions) }
}
