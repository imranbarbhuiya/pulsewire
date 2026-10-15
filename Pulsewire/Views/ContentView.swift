import SwiftUI

struct ContentView: View {
    @State private var settings = AppSettings.shared
    @State private var health = HealthKitManager.shared
    @State private var sync = SyncManager.shared
    @State private var selection = 0
    @State private var feedback = 0

    var body: some View {
        TabView(selection: $selection) {
            Tab("Status", systemImage: "arrow.triangle.2.circlepath", value: 0) {
                NavigationStack {
                    List {
                        if !settings.isConfigured {
                            ContentUnavailableView {
                                Label("Connect Your Webhook", systemImage: "point.3.connected.trianglepath.dotted")
                            } description: {
                                Text("Send the health metrics you choose directly to your own HTTPS endpoint.")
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
                            Button {
                                Task {
                                    do { try await sync.syncNow(); feedback += 1 }
                                    catch { feedback -= 1 }
                                }
                            } label: {
                                Label("Sync Now", systemImage: "arrow.clockwise")
                            }
                            .disabled(sync.isSyncing || !settings.isConfigured || settings.enabledMetrics.isEmpty)
                            .sensoryFeedback(.success, trigger: feedback) { old, new in new > old }
                            .sensoryFeedback(.error, trigger: feedback) { old, new in new < old }
                        }
                        Section {
                            LabeledContent("Enabled Metrics", value: "\(settings.enabledMetrics.count)")
                            if let host = settings.endpoint?.host {
                                LabeledContent("Destination", value: host)
                            }
                        } footer: {
                            Text("Background sync runs when iOS delivers Health updates. Failed uploads retry on the next sync or when you reopen the app.")
                        }
                    }
                    .navigationTitle("Pulsewire")
                }
            }

            Tab("Metrics", systemImage: "heart.text.square", value: 1) {

                NavigationStack {
                    Form {
                        Section {
                            ForEach(HealthMetric.allCases) { metric in
                                Toggle(isOn: Binding(
                                    get: { settings.enabledMetrics.contains(metric.rawValue) },
                                    set: { enabled in
                                        if enabled { settings.enabledMetrics.insert(metric.rawValue) }
                                        else { settings.enabledMetrics.remove(metric.rawValue) }
                                        Task {
                                            if enabled { await health.requestAuthorization() }
                                            else { await health.updateObservers() }
                                        }
                                    }
                                )) {
                                    Label(metric.rawValue, systemImage: metric.sfSymbol)
                                }
                            }
                        } footer: {
                            Text("Only enabled metrics are sent. The first sync reads their available history in batches. Turning a metric off stops its background delivery.")
                        }
                        Section {
                            Button {
                                Task { await health.requestAuthorization() }
                            } label: {
                                Label(health.isRequestingAuthorization ? "Requesting Access…" : "Review Health Access", systemImage: "heart.text.square")
                            }
                            .disabled(settings.enabledMetrics.isEmpty || health.isRequestingAuthorization || !health.isAvailable)
                            if let error = health.authorizationError { Text(error).foregroundStyle(.secondary) }
                        } footer: {
                            Text("Pulsewire requests read-only access for enabled metrics. Health keeps your permission choices private; empty results can mean no data or no read access. Manage existing permissions in the Health app.")
                        }
                    }
                    .disabled(sync.isSyncing || health.isRequestingAuthorization)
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
