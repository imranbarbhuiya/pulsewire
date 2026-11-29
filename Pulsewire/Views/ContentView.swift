import SwiftUI
import UIKit

struct ContentView: View {
    @State private var settings = AppSettings.shared
    @State private var health = HealthKitManager.shared
    @State private var sync = SyncManager.shared
    @State private var slack = SlackSyncManager.shared
    @State private var selection = 0
    @State private var feedback = 0

    var body: some View {
        TabView(selection: $selection) {
            Tab("Status", systemImage: "arrow.triangle.2.circlepath", value: 0) {
                NavigationStack {
                    List {
                        if !settings.canSync {
                            ContentUnavailableView {
                                Label("Connect a Destination", systemImage: "point.3.connected.trianglepath.dotted")
                            } description: {
                                Text("Update your Slack status with stress and energy estimates, or send selected Health data to your own webhook.")
                            } actions: {
                                Button("Open Settings") { selection = 2 }
                            }
                        } else if settings.enabledMetrics.isEmpty {
                            ContentUnavailableView {
                                Label("Choose Your Metrics", systemImage: "heart.text.square")
                            } description: {
                                Text("Choose what to share, then allow read access in Health.")
                            } actions: {
                                Button("Choose Metrics") { selection = 1 }
                            }
                        }
                        Section("Sync") {
                            if sync.isSyncing {
                                HStack {
                                    ProgressView()
                                    Text(sync.syncProgress).foregroundStyle(.secondary)
                                }
                                .accessibilityElement(children: .combine)
                            } else {
                                Label(settings.lastSyncStatus, systemImage: "arrow.triangle.2.circlepath")
                            }
                            if let date = settings.lastSyncDate {
                                LabeledContent("Last Completed") {
                                    Text(date, format: .dateTime.month().day().hour().minute())
                                }
                            }
                            if let bgDate = settings.lastBackgroundSyncDate {
                                LabeledContent("Last Auto-Sync") {
                                    Text(bgDate, format: .dateTime.month().day().hour().minute())
                                }
                            }
                            if UIApplication.shared.backgroundRefreshStatus != .available {
                                Label("Background App Refresh is off in iOS Settings.", systemImage: "exclamationmark.triangle")
                                    .foregroundStyle(.secondary)
                            }
                            Button {
                                Task {
                                    do { try await sync.syncNow(); feedback += 1 }
                                    catch { feedback -= 1 }
                                }
                            } label: {
                                Label("Sync Now", systemImage: "arrow.clockwise")
                            }
                            .disabled(sync.isSyncing || !settings.canSync || settings.enabledMetrics.isEmpty)
                            .sensoryFeedback(.success, trigger: feedback) { old, new in new > old }
                            .sensoryFeedback(.error, trigger: feedback) { old, new in new < old }
                        }
                        if let estimate = sync.estimates {
                            Section {
                                TimelineView(.periodic(from: .now, by: 60)) { timeline in
                                    LabeledContent("Stress", value: estimate.stress.map { $0.isFresh(at: timeline.date) ? "~\($0.value)/100 · \($0.confidence) confidence" : "Out of date" } ?? (estimate.state == "active" ? "Active / recovering" : "Unavailable"))
                                    LabeledContent("Energy", value: estimate.energy.map { $0.isFresh(at: timeline.date) ? "~\($0.value)/100 · \($0.confidence) confidence" : "Out of date" } ?? "Unavailable")
                                }
                                if let readiness = estimate.readiness {
                                    LabeledContent("Readiness", value: "~\(readiness.score)/100 · HRV \(readiness.status)")
                                }
                                if let sri = estimate.sleepRegularity {
                                    LabeledContent("Sleep Regularity", value: "\(Int(sri.rounded()))/100")
                                }
                                if let hr = estimate.sleepingHeartRate {
                                    LabeledContent("Sleeping HR", value: "\(hr.formatted(.number.precision(.fractionLength(0...1)))) bpm")
                                }
                                if let vitals = estimate.vitals {
                                    LabeledContent("Overnight Vitals", value: vitals.outlierCount == 0 ? "Normal" : "\(vitals.status.capitalized) (\(vitals.outlierCount) shifted)")
                                }
                                if let load = estimate.trainingLoad, let ratio = load.ratio {
                                    LabeledContent("Workload (7d/28d)", value: "\(ratio.formatted(.number.precision(.fractionLength(1...2))))× (\(load.source))")
                                }
                                if let balance = estimate.autonomicBalance, balance.observedMinutes > 0 {
                                    LabeledContent("Daytime Balance", value: "\(balance.recoveryMinutes)m rest · \(balance.stressMinutes)m stress")
                                }
                                LabeledContent("Baseline", value: "\(estimate.baselineDays) days")
                                ForEach(estimate.context, id: \.self) { Text($0).foregroundStyle(.secondary) }
                                if settings.slackEnabled { Text(slack.statusMessage).foregroundStyle(.secondary) }
                            } header: {
                                Label("Stress & Energy", systemImage: "waveform.path.ecg")
                            } footer: {
                                Text("Personal estimates for fun, not measured stress or remaining calories. The same estimates go to Slack and your webhook. Missing or old readings are shown as unavailable.")
                            }
                        }
                        Section {
                            LabeledContent("Enabled Metrics", value: "\(settings.enabledMetrics.count)")
                            if let host = settings.endpoint?.host {
                                LabeledContent("Destination", value: host)
                            }
                        } footer: {
                            Text("Auto-sync runs via HealthKit background delivery and iOS Background App Refresh. If your iPhone is locked when new Watch data arrives, Pulsewire retries automatically once unlocked or during the next background refresh.")
                        }
                    }
                    .navigationTitle("Pulsewire")
                }
            }

            Tab("Metrics", systemImage: "heart.text.square", value: 1) {
                NavigationStack {
                    Form {
                        if sync.isSyncing {
                            Section {
                                HStack {
                                    ProgressView()
                                    Text(sync.syncProgress.isEmpty ? "Syncing…" : sync.syncProgress)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        Section {
                            Button {
                                Task { await health.requestAuthorization() }
                            } label: {
                                Label(health.isRequestingAuthorization ? "Requesting Access…" : "Review Health Access", systemImage: "heart.text.square")
                            }
                            .disabled(settings.enabledMetrics.isEmpty || health.isRequestingAuthorization || !health.isAvailable)
                            if settings.enabledMetrics.count < HealthMetric.allCases.count {
                                Button {
                                    settings.enabledMetrics.formUnion(HealthMetric.allCases.map(\.rawValue))
                                    Task { await health.requestAuthorization() }
                                } label: {
                                    Label("Enable All Metrics", systemImage: "checkmark.circle")
                                }
                                .disabled(health.isRequestingAuthorization || !health.isAvailable)
                            }
                            if let error = health.authorizationError { Text(error).foregroundStyle(.secondary) }
                        } footer: {
                            Text("Toggle the metrics you want, then tap Review Health Access to grant read-only permission. Health keeps your choices private; manage existing permissions in the Health app.")
                        }
                        Section {
                            ForEach(HealthMetric.allCases) { metric in
                                Toggle(isOn: Binding(
                                    get: { settings.enabledMetrics.contains(metric.rawValue) },
                                    set: { enabled in
                                        if enabled { settings.enabledMetrics.insert(metric.rawValue) }
                                        else { settings.enabledMetrics.remove(metric.rawValue) }
                                        Task { await health.updateObservers() }
                                    }
                                )) {
                                    Label(metric == .heartRateVariability ? "HRV (SDNN)" : metric.rawValue, systemImage: metric.sfSymbol)
                                }
                                .disabled(health.isRequestingAuthorization)
                            }
                        } footer: {
                            Text("Only enabled metrics are read. Webhook sync sends their available history in batches. Turning a metric off stops its background delivery.")
                        }
                    }
                    .navigationTitle("Metrics")
                }
            }

            Tab("Settings", systemImage: "gearshape", value: 2) {
                NavigationStack { SettingsView() }
            }
        }
    }
}

#Preview { ContentView() }
