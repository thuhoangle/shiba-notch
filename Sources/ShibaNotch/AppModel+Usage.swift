import Foundation
import NotchCore

extension AppModel {
    private static let usageInterval: Duration = .seconds(5 * 60)

    /// Reads only what the transcripts gained since the last call. A call during a running
    /// refresh queues one more pass, since the running scan may already be past the file that
    /// just changed. `onlyIfOlderThan` lets panel hovers skip the walk over ~/.claude/projects.
    func refreshUsage(onlyIfOlderThan minimumAge: TimeInterval? = nil) {
        if let minimumAge, let last = usageRefreshedAt,
           Date().timeIntervalSince(last) < minimumAge { return }
        guard usageRefresh == nil else {
            usageRefreshQueued = true
            return
        }
        let store = usageStore
        usageRefresh = Task { [weak self] in
            let report = await store.refresh(now: Date())
            guard let self else { return }
            usage = report.preferring(claudeLimits, now: Date())
            usageRefreshedAt = Date()
            usageRefresh = nil
            if usageRefreshQueued {
                usageRefreshQueued = false
                refreshUsage()
            }
        }
    }

    func startUsagePolling() {
        usageTimer = Task { [weak self] in
            while !Task.isCancelled {
                self?.refreshUsage()
                do {
                    try await Task.sleep(for: Self.usageInterval)
                } catch {
                    return
                }
            }
        }
    }
}
