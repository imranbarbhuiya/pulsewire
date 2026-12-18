import SwiftUI
import UIKit

struct ContentView: View {
    @State private var settings = AppSettings.shared
    @State private var health = HealthKitManager.shared
    @State private var sync = SyncManager.shared
    @State private var slack = SlackSyncManager.shared
    @State private var selection = 0
    @State private var feedback = 0
    @State private var localError: String?

    private func refreshOnDevice() async {
        localError = nil
        do {
            try await sync.refreshLocally()
        } catch {
            localError = HealthKitManager.isAuthorizationUndetermined(error)
                ? "Review Health access for your selected metrics, then refresh."
                : error.localizedDescription
        }
    }

    private var exampleLink: some View {
        NavigationLink {
            ExampleDayView()
        } label: {
            Label("Explore a Sample Day", systemImage: "sun.max")
        }
    }

    var body: some View {
        TabView(selection: $selection) {
            Tab("Status", systemImage: "arrow.triangle.2.circlepath", value: 0) {
                NavigationStack {
                    List {
                        if let report = sync.report, !settings.enabledMetrics.isEmpty {
                            WellnessSections(report: report)
                        } else if settings.enabledMetrics.isEmpty {
                            Section {
                                VStack(alignment: .leading, spacing: 12) {
                                    Image(systemName: "waveform.path.ecg").font(.largeTitle).foregroundStyle(.teal)
                                    Text("Stress & Energy").font(.title2.bold())
                                    Text("See how sleep, activity and heart readings shape your day. Choose what Pulsewire can read in Apple Health.")
                                        .foregroundStyle(.secondary)
                                    Button("Choose Metrics") { selection = 1 }
                                        .buttonStyle(.borderedProminent)
                                }
                                .padding(.vertical, 10)
                            }
                        }
                        if !settings.canSync {
                            Section {
                                if !settings.enabledMetrics.isEmpty {
                                    if sync.isSyncing {
                                        ProgressView(sync.syncProgress)
                                    } else {
                                        if sync.report == nil || localError != nil || sync.report?.snapshot.inputMetrics.isEmpty == true {
                                            Button("Review Health Access", systemImage: "heart.text.square") {
                                                Task {
                                                    await health.requestAuthorization()
                                                    if let error = health.authorizationError { localError = error }
                                                    else { await refreshOnDevice() }
                                                }
                                            }
                                            .disabled(sync.isSyncing || health.isRequestingAuthorization || !health.isAvailable)
                                        }
                                        Button("Refresh on This iPhone", systemImage: "arrow.clockwise") {
                                            Task { await refreshOnDevice() }
                                        }
                                        .disabled(health.isRequestingAuthorization)
                                    }
                                    if let localError { Text(localError).foregroundStyle(.secondary) }
                                }
                                exampleLink
                            } header: {
                                Label("On this iPhone", systemImage: "lock.fill")
                            } footer: {
                                Text("No account required. Your data stays on this iPhone unless you connect Slack or a webhook in Settings.")
                            }
                        } else {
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
                                exampleLink
                            }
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
                            if !settings.canSync && !WellnessCalculator.coreMetrics.isSubset(of: settings.enabledMetrics) {
                                Button("Select Stress & Energy Metrics", systemImage: "waveform.path.ecg") {
                                    settings.enabledMetrics.formUnion(WellnessCalculator.coreMetrics)
                                }
                                .disabled(sync.isSyncing || health.isRequestingAuthorization)
                            }
                            Button {
                                Task { await health.requestAuthorization() }
                            } label: {
                                Label(health.isRequestingAuthorization ? "Requesting Access…" : "Review Health Access", systemImage: "heart.text.square")
                            }
                            .disabled(sync.isSyncing || settings.enabledMetrics.isEmpty || health.isRequestingAuthorization || !health.isAvailable)
                            if settings.enabledMetrics.count < HealthMetric.allCases.count {
                                Button {
                                    settings.enabledMetrics.formUnion(HealthMetric.allCases.map(\.rawValue))
                                    Task { await health.requestAuthorization() }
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
                            Text(settings.isConfigured ? "Your webhook receives the enabled metrics and their available history. Turning off a metric stops future collection." : "Stress uses resting HRV. Energy needs sleep and a recent heart reading. Activity helps distinguish exercise from stress.")
                        }
                    }
                    .navigationTitle("Metrics")
                }
            }

            Tab("Settings", systemImage: "gearshape", value: 2) {
                NavigationStack { SettingsView() }
            }
        }
        .onChange(of: settings.enabledMetrics) { _, _ in
            sync.clearReport()
            localError = nil
        }
    }
}

#Preview { ContentView() }
