import SwiftUI
import WatchConnectivity

@MainActor
@Observable
private final class PhoneReport: NSObject, WCSessionDelegate {
    var summary: DaySummary?

    override init() {
        super.init()
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        if activationState == .activated { receive(session.receivedApplicationContext["summary"] as? Data) }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        receive(applicationContext["summary"] as? Data)
    }

    private nonisolated func receive(_ data: Data?) {
        let summary = data.flatMap { try? JSONDecoder().decode(DaySummary.self, from: $0) }
        Task { @MainActor in self.summary = summary }
    }
}

@main
struct PulsewireWatchApp: App {
    @State private var phone = PhoneReport()

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                TimelineView(.everyMinute) { context in
                    if let report = phone.summary, report.isCurrent(at: context.date) {
                        List {
                            LabeledContent("Sleep", value: report.scores[0]).foregroundStyle(.cyan)
                            LabeledContent("Recovery", value: report.scores[1]).foregroundStyle(.green)
                            LabeledContent("Strain", value: report.scores[2]).foregroundStyle(.orange)
                            Text("Updated \(report.date.formatted(date: .omitted, time: .shortened))")
                                .font(.caption2).foregroundStyle(.secondary)
                        }.privacySensitive()
                    } else {
                        Text("Enable Widget & Watch in Pulsewire Settings and refresh on iPhone.")
                            .font(.footnote).multilineTextAlignment(.center)
                    }
                }.navigationTitle("Today")
            }
        }
    }
}
