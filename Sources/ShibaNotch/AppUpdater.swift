import Foundation
import NotchCore
import Sparkle
import os

/// Runs Sparkle and answers it from the notch instead of Sparkle's own windows.
///
/// A found update is dismissed at once and only offered; Update starts a new check that installs
/// what it finds. Holding Sparkle's reply open until the user decides would stop its daily checks.
@MainActor
final class AppUpdater: NSObject {
    private static let log = Logger(subsystem: "dev.shiba.notch", category: "update")
    private static let blockerPoll: Duration = .seconds(1)
    private static let sessionPoll: Duration = .milliseconds(100)

    private let currentBlocker: () -> RestartBlocker?
    private let onChange: (AppUpdate, _ byUser: Bool) -> Void
    private var sparkle: SPUUpdater?

    private var state = AppUpdate.idle
    /// The running session was started by Update, so it installs what it finds.
    private var isInstalling = false
    /// Cancel was clicked; Sparkle takes a moment, or has not handed over a way to cancel yet.
    private var isCanceled = false
    /// A check the user asked for, waiting for Sparkle to finish a session of its own.
    private var startTask: Task<Void, Never>?
    private var received: UInt64 = 0
    private var expected: UInt64 = 0
    private var cancelRequest: (() -> Void)?
    private var restart: ((SPUUserUpdateChoice) -> Void)?
    private var waitTask: Task<Void, Never>?

    /// - Returns: nil when Sparkle refuses to run this copy, such as a build without its key.
    init?(
        currentBlocker: @escaping () -> RestartBlocker?,
        onChange: @escaping (AppUpdate, _ byUser: Bool) -> Void
    ) {
        self.currentBlocker = currentBlocker
        self.onChange = onChange
        super.init()
        let sparkle = SPUUpdater(
            hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: self)
        do {
            try sparkle.start()
        } catch {
            Self.log.error("Updates are off: \(error, privacy: .public)")
            return nil
        }
        self.sparkle = sparkle
    }

    var checksAutomatically: Bool {
        get { sparkle?.automaticallyChecksForUpdates ?? false }
        set { sparkle?.automaticallyChecksForUpdates = newValue }
    }

    var installsAutomatically: Bool {
        get { UserDefaults.standard.bool(forKey: AppUpdate.installsAutomaticallyKey) }
        set { UserDefaults.standard.set(newValue, forKey: AppUpdate.installsAutomaticallyKey) }
    }

    var lastCheck: Date? { sparkle?.lastUpdateCheckDate }

    func check() {
        guard !state.isBusy else { return }
        move(to: .checking)
        startOnceIdle(installing: false)
    }

    func install() {
        guard !state.isBusy, let version = state.version else { return }
        move(to: .downloading(version, percent: nil))
        startOnceIdle(installing: true)
    }

    func cancel() {
        guard case .downloading(let version, _) = state else { return }
        if let startTask {
            startTask.cancel()
            self.startTask = nil
        } else {
            isCanceled = true
            cancelRequest?()
        }
        move(to: .available(version))
    }

    func restartNow() {
        guard let restart, let version = state.version else { return }
        waitTask?.cancel()
        self.restart = nil
        move(to: .installing(version))
        restart(.install)
    }

    /// The outcome of a session the user canceled, or that they did not start and no longer want.
    private var ignoresSession: Bool { isCanceled || startTask != nil }

    /// Waits by polling: Sparkle refuses a check while it works out when to check next, and
    /// tells no delegate when that is over.
    private func startOnceIdle(installing: Bool) {
        startTask = Task { [weak self] in
            while self?.sparkle?.sessionInProgress == true {
                do {
                    try await Task.sleep(for: Self.sessionPoll)
                } catch {
                    return
                }
            }
            guard let self, !Task.isCancelled else { return }
            self.startTask = nil
            self.isInstalling = installing
            self.isCanceled = false
            self.sparkle?.checkForUpdates()
        }
    }

    private func move(to state: AppUpdate, byUser: Bool = true) {
        guard state != self.state else { return }
        self.state = state
        onChange(state, byUser)
    }

    private func restartOnceFree() {
        waitTask = Task { [weak self] in
            while let self, let blocker = self.currentBlocker() {
                guard let version = self.state.version else { return }
                self.move(to: .waiting(version, for: blocker))
                do {
                    try await Task.sleep(for: Self.blockerPoll)
                } catch {
                    return
                }
            }
            self?.restartNow()
        }
    }

    private func endCycle() {
        isInstalling = false
        isCanceled = false
        cancelRequest = nil
        restart = nil
        waitTask?.cancel()
        guard startTask == nil, state.isBusy else { return }
        move(to: state.version.map(AppUpdate.available) ?? .idle)
    }

    private func receive(_ cancellation: @escaping () -> Void) {
        cancelRequest = cancellation
        if isCanceled { cancellation() }
    }

    private static func reason(for error: any Error) -> String {
        var codes: Set<Int> = []
        var current: NSError? = error as NSError
        while let error = current {
            if error.domain == NSURLErrorDomain { return offline }
            if error.domain == SUSparkleErrorDomain { codes.insert(error.code) }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        if !codes.isDisjoint(with: [
            Int(SUError.signatureError.rawValue), Int(SUError.validationError.rawValue),
        ]) {
            return "Its signature is wrong. Nothing was installed."
        }
        if codes.contains(Int(SUError.downloadError.rawValue)) { return offline }
        return "This version keeps running. Try again later."
    }

    private static let offline = "Check your connection, then try again."
}

extension AppUpdater: SPUUserDriver {
    /// Info.plist answers this with SUEnableAutomaticChecks, so Sparkle never asks.
    func show(
        _ request: SPUUpdatePermissionRequest,
        reply: @escaping (SUUpdatePermissionResponse) -> Void
    ) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        receive(cancellation)
    }

    func showUpdateFound(
        with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
        reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
        cancelRequest = nil
        guard !ignoresSession else {
            reply(.dismiss)
            return
        }
        let version = appcastItem.displayVersionString
        // The restart that follows still waits for approvals, chats and recordings.
        if installsAutomatically { isInstalling = true }
        guard isInstalling else {
            // Not through move(to:), which drops a repeat: the next daily check finds the same
            // version again, and has to bring back an offer the user put off.
            self.state = .available(version)
            onChange(self.state, state.userInitiated)
            reply(.dismiss)
            return
        }
        move(to: .downloading(version, percent: nil))
        reply(.install)
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {}

    func showUpdateNotFoundWithError(
        _ error: any Error, acknowledgement: @escaping () -> Void
    ) {
        if !ignoresSession { move(to: .upToDate) }
        acknowledgement()
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        Self.log.error("Update failed: \(error, privacy: .public)")
        if !ignoresSession {
            move(to: .failed(version: state.version, reason: Self.reason(for: error)))
        }
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        receive(cancellation)
        received = 0
        expected = 0
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        expected = expectedContentLength
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        received += length
        guard !ignoresSession, let version = state.version else { return }
        move(to: .downloading(version, received: received, expected: expected))
    }

    func showDownloadDidStartExtractingUpdate() {
        cancelRequest = nil
        guard !ignoresSession, let version = state.version else { return }
        move(to: .installing(version))
    }

    func showExtractionReceivedProgress(_ progress: Double) {}

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        guard !ignoresSession else {
            // Not .dismiss, which would install it when ShibaNotch next quits.
            reply(.skip)
            return
        }
        restart = reply
        restartOnceFree()
    }

    func showInstallingUpdate(
        withApplicationTerminated applicationTerminated: Bool,
        retryTerminatingApplication: @escaping () -> Void
    ) {}

    func showUpdateInstalledAndRelaunched(
        _ relaunched: Bool, acknowledgement: @escaping () -> Void
    ) {
        acknowledgement()
    }

    func dismissUpdateInstallation() {}
}

extension AppUpdater: SPUUpdaterDelegate {
    func updater(
        _ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,
        error: (any Error)?
    ) {
        endCycle()
    }
}
