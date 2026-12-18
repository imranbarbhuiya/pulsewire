import SwiftUI
import UIKit

struct ContentView: View {
    @State private var sync = SyncManager.shared
    @State private var settings = AppSettings.shared
    @State private var example: WellnessReport?
    @State private var loading = false
    @State private var metrics = false
    @State private var error: String?

    var body: some View {
        WellnessTabs(report: example ?? sync.report, demo: example != nil) {
            if example != nil {
                example = nil
            } else {
                loading = true
                Task {
                    example = await Task.detached { DailyHistory.sample() }.value
                    loading = false
                }
            }
        } configure: {
            metrics = true
        } refresh: {
            Task {
                error = nil
                do {
                    if settings.canSync { try await sync.syncNow() }
                    else { try await sync.refreshLocally() }
                } catch {
                    self.error = HealthKitManager.isAuthorizationUndetermined(error)
                        ? "Review Health access for the selected metrics in Settings, then refresh."
                        : error.localizedDescription
                }
            }
        }
        .id(example != nil)
        .task { SummarySharing.shared.publish(sync.report) }
        .overlay { if loading { ProgressView().controlSize(.large) } }
        .disabled(loading)
        .sheet(isPresented: $metrics) {
            NavigationStack {
                MetricsView()
                    .toolbar { Button("Done") { metrics = false } }
            }
        }
        .alert("Couldn’t refresh", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("Review Metrics") { metrics = true }
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
        .onChange(of: settings.enabledMetrics) { _, _ in sync.clearReport() }
    }
}

struct MetricsView: View {
    @State private var health = HealthKitManager.shared
    @State private var sync = SyncManager.shared
    @State private var settings = AppSettings.shared

    var body: some View {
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
                if !settings.canSync && !WellnessCalculator.coreMetrics.isSubset(of: settings.enabledMetrics) {
                    Button("Select Sleep, Heart & Activity", systemImage: "waveform.path.ecg") {
                        settings.enabledMetrics.formUnion(WellnessCalculator.coreMetrics)
                    }
                    .disabled(sync.isSyncing || health.isRequestingAuthorization)
                }
                Button {
                    Task {
                        await health.requestAuthorization()
                        await sync.refreshIfNeeded(afterAccessReview: true)
                    }
                } label: {
                    Label(health.isRequestingAuthorization ? "Requesting Access…" : "Review Health Access", systemImage: "heart.text.square")
                }
                .disabled(sync.isSyncing || settings.enabledMetrics.isEmpty || health.isRequestingAuthorization || !health.isAvailable)
                if settings.enabledMetrics.count < HealthMetric.allCases.count {
                    Button {
                        settings.enabledMetrics.formUnion(HealthMetric.allCases.map(\.rawValue))
                        Task {
                            await health.requestAuthorization()
                            await sync.refreshIfNeeded(afterAccessReview: true)
                        }
                    } label: {
                        Label("Enable All Metrics", systemImage: "checkmark.circle")
                    }
                    .disabled(sync.isSyncing || health.isRequestingAuthorization || !health.isAvailable)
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
                    .disabled(sync.isSyncing || health.isRequestingAuthorization)
                }
            } footer: {
                if settings.needsWebhookConsent {
                    Text("Webhook uploads are paused. Review your selection in Settings → Custom Webhook to resume sharing.")
                } else if settings.isConfigured {
                    Text("Your webhook receives selected readings. Removing a metric stops sharing it. Adding any metric pauses uploads until you approve the new selection.")
                } else {
                    Text("Stress uses resting HRV. Energy needs sleep and a recent heart reading. Activity helps distinguish exercise from stress.")
                }
            }
        }
        .navigationTitle("Health Metrics")
    }
}

struct SyncSection: View {
    @State private var sync = SyncManager.shared
    @State private var settings = AppSettings.shared
    @State private var slack = SlackSyncManager.shared
    @State private var feedback = 0

    var body: some View {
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
            if settings.slackEnabled { Text(slack.statusMessage).foregroundStyle(.secondary) }
            if let host = settings.endpoint?.host {
                LabeledContent("Destination", value: host)
            }
        }
    }
}
