import Foundation
import WatchConnectivity
import WidgetKit

@MainActor
final class SummarySharing: NSObject, WCSessionDelegate {
    static let shared = SummarySharing()
    private var latest: DaySummary?

    func publish(_ report: WellnessReport?) {
        let defaults = UserDefaults.standard
        let enabled = defaults.bool(forKey: "shareDailySummary")
        // A phone that never shared has no stale Watch context or widget file to clear.
        guard enabled || defaults.bool(forKey: "didShareDailySummary") else { return }
        if enabled { defaults.set(true, forKey: "didShareDailySummary") }
        let history = enabled ? report?.history : nil
        latest = history.map {
            DaySummary(date: $0.asOf, sleep: $0.night($0.asOf)?.performance,
                       recovery: $0.day($0.asOf)?.score, strain: $0.activity($0.asOf)?.strain)
        }
        if var file = DaySummary.file {
            if let latest {
                do {
                    // Only this opt-in summary needs to survive a locked widget refresh.
                    try JSONEncoder().encode(latest).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                    var attributes = URLResourceValues()
                    attributes.isExcludedFromBackup = true
                    try file.setResourceValues(attributes)
                } catch { /* Keep the last successful atomic write until the next refresh. */ }
            } else { try? FileManager.default.removeItem(at: file) }
            WidgetCenter.shared.reloadTimelines(ofKind: "DailySummary")
        }
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        if session.activationState == .activated { send() }
        else { session.activate() }
    }

    private func send() {
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        let payload = latest.flatMap { try? JSONEncoder().encode($0) } ?? Data()
        try? session.updateApplicationContext(["summary": payload])
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        Task { @MainActor in self.send() }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in self.send() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }
}
