import Foundation

/// Where an update of ShibaNotch itself stands, with the words the banner and Settings show.
public enum AppUpdate: Equatable, Sendable {
    /// How long the offer stays under the notch; Settings keeps it after that.
    public static let offerSeconds = 20

    case idle
    case checking
    case upToDate
    case available(String)
    /// `percent` is nil until the server says how large the download is.
    case downloading(String, percent: Int?)
    case installing(String)
    /// Verified, and holding the restart until the blocker is gone.
    case waiting(String, for: RestartBlocker)
    /// `version` is nil when the check failed, so there was nothing to install yet.
    case failed(version: String?, reason: String)

    public static func downloading(
        _ version: String, received: UInt64, expected: UInt64
    ) -> AppUpdate {
        guard expected > 0 else { return .downloading(version, percent: nil) }
        let fraction = Double(received) / Double(expected)
        return .downloading(version, percent: Int((min(1, fraction) * 100).rounded(.down)))
    }

    public static let installsAutomaticallyKey = "installsUpdatesAutomatically"

    public var version: String? {
        switch self {
        case .idle, .checking, .upToDate: nil
        case .available(let version), .downloading(let version, _), .installing(let version),
            .waiting(let version, _): version
        case .failed(let version, _): version
        }
    }

    public var isBusy: Bool {
        switch self {
        case .checking, .downloading, .installing, .waiting: true
        case .idle, .upToDate, .available, .failed: false
        }
    }

    /// An offer shows only while its time lasts; work the user started shows until it ends.
    public func showsBanner(isOffering: Bool) -> Bool {
        switch self {
        case .idle, .checking, .upToDate: false
        case .available: isOffering
        case .downloading, .installing, .waiting: true
        case .failed(let version, _): version != nil && isOffering
        }
    }

    public var title: String {
        switch self {
        case .idle: "Not checked yet"
        case .checking: "Checking…"
        case .upToDate: "Up to date"
        case .available(let version): "ShibaNotch \(version) is out"
        case .downloading(let version, _), .installing(let version): "Updating to \(version)"
        case .waiting(let version, _): "\(version) is ready"
        case .failed(let version?, _): "Could not update to \(version)"
        case .failed(nil, _): "Could not check for updates"
        }
    }

    public func detail(current: String) -> String? {
        switch self {
        case .idle, .checking, .upToDate: nil
        case .available: "You have \(current). It restarts when done."
        case .downloading(_, let percent?): "Downloading, \(percent)%"
        case .downloading(_, nil): "Downloading…"
        case .installing: "Installing. ShibaNotch restarts in a moment."
        case .waiting(_, let blocker): "Restarts when \(blocker.ending)"
        case .failed(_, let reason): reason
        }
    }
}

/// Work a restart would cut off.
public enum RestartBlocker: Equatable, Sendable {
    case approval
    case chat
    case recording

    /// Approvals come first: they are the quickest for the user to clear.
    public init?(hasApprovals: Bool, isChatAnswering: Bool, isRecording: Bool) {
        if hasApprovals {
            self = .approval
        } else if isChatAnswering {
            self = .chat
        } else if isRecording {
            self = .recording
        } else {
            return nil
        }
    }

    var ending: String {
        switch self {
        case .approval: "you answer the waiting request"
        case .chat: "your chat finishes"
        case .recording: "the simulator recording stops"
        }
    }
}
