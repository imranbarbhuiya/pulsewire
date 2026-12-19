import SwiftUI
import UIKit

struct SettingsView: View {
    @State private var settings = AppSettings.shared
    @State private var sync = SyncManager.shared
    @State private var slackEnabled = false
    @State private var slackToken = ""
    @State private var savingSlack = false
    @State private var message: String?
    @AppStorage("shareDailySummary") private var shareDailySummary = false

    var body: some View {
        Form {
            Section {
                NavigationLink { MetricsView() } label: {
                    Label("Health Metrics", systemImage: "heart.text.square")
                }
                NavigationLink { WebhookView() } label: {
                    LabeledContent {
                        Text(settings.isConfigured ? "Allowed" : settings.needsWebhookConsent ? "Paused" : "Off")
                    } label: {
                        Label("Custom Webhook", systemImage: "link")
                    }
                }
                .disabled(savingSlack)
                NavigationLink { PrivacyView() } label: {
                    Label("Privacy & Data", systemImage: "hand.raised")
                }
                NavigationLink { AssistantView() } label: {
                    Label("Assistants & MCP", systemImage: "bubble.left.and.bubble.right")
                }
                NavigationLink { CoverageView(report: sync.report) } label: {
                    Label("Data Coverage", systemImage: "chart.bar.xaxis")
                }
                NavigationLink { PreferencesView() } label: {
                    Label("Sleep & Reminders", systemImage: "moon.stars")
                }
            } footer: {
                Text("Your journal stays on this iPhone. Allowing Health access does not turn on sharing.")
            }
            Section {
                Toggle("Widget & Watch", isOn: $shareDailySummary)
                    .onChange(of: shareDailySummary) { SummarySharing.shared.publish(sync.report) }
            } footer: {
                Text("Share today’s sleep, recovery, strain and refresh time with the widget and paired Apple Watch. Scores may be visible on your Lock Screen. Turning this off clears them on the next widget refresh and Watch connection.")
            }
            if settings.canSync { SyncSection() }

            Section {
                Toggle("Update Slack Automatically", isOn: $slackEnabled)
                SecureField("Slack User OAuth Token", text: $slackToken)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityLabel("Slack user OAuth token")
                Button("Save Slack Settings", systemImage: "checkmark") {
                    savingSlack = true
                    Task {
                        defer { savingSlack = false }
                        do {
                            let value = slackToken.trimmingCharacters(in: .whitespacesAndNewlines)
                            if slackEnabled && !value.hasPrefix("xoxp-") {
                                message = "Use a Slack user OAuth token beginning with xoxp-, with users.profile:read and users.profile:write permissions."
                                return
                            }
                            let previous = try settings.slackToken
                            if value.isEmpty { try KeychainHelper.shared.delete(key: "slackToken") }
                            else { try KeychainHelper.shared.store(key: "slackToken", value: value) }
                            if previous != value { SlackSyncManager.shared.resetPublishedStatus() }
                            settings.slackEnabled = slackEnabled
                            if slackEnabled {
                                if !settings.hasSavedWebhook {
                                    settings.enabledMetrics.formUnion(WellnessCalculator.coreMetrics)
                                }
                                await HealthKitManager.shared.requestAuthorization()
                            } else {
                                await HealthKitManager.shared.updateObservers()
                            }
                            message = "Slack settings saved. Use Sync Now to check your baseline and update your status."
                        } catch { message = error.localizedDescription }
                    }
                }
            } header: {
                Text("Slack")
            } footer: {
                Text("Only stress and energy estimates appear in your Slack status. Anyone who can see your status can see them. Slack receives no raw Health readings. Your token stays in Keychain. Pulsewire respects manual statuses.")
            }
            .disabled(sync.isSyncing || savingSlack)

            Section {
                NavigationLink {
                    SyncDiagnosticsView()
                } label: {
                    Label("Sync Diagnostics", systemImage: "stethoscope")
                }
            } footer: {
                Text("View recent manual and background sync triggers, durations, and queue status. Raw health values and tokens are never logged.")
            }
        }
        .navigationTitle("Settings")
        .task {
            slackEnabled = settings.slackEnabled
            do {
                slackToken = try settings.slackToken ?? ""
            }
            catch { message = error.localizedDescription }
        }
        .alert("Connection", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) { message = nil }
        } message: { Text(message ?? "") }
    }
}

struct SyncDiagnosticsView: View {
    @State private var settings = AppSettings.shared
    @State private var sync = SyncManager.shared

    private var refreshStatusText: String {
        switch UIApplication.shared.backgroundRefreshStatus {
        case .available: "Available"
        case .denied: "Denied (Off in iOS Settings)"
        case .restricted: "Restricted"
        @unknown default: "Unknown"
        }
    }

    var body: some View {
        List {
            Section("System") {
                LabeledContent("Background App Refresh", value: refreshStatusText)
                LabeledContent("Queued Outbox Batch", value: sync.hasPendingBatch ? "1 pending" : "Empty")
                LabeledContent("Pending Unlock Retry", value: settings.pendingBackgroundSync ? "Yes" : "No")
                if let bgDate = settings.lastBackgroundSyncDate {
                    LabeledContent("Last Auto-Sync") {
                        Text(bgDate, format: .dateTime.month().day().hour().minute())
                    }
                }
            }

            Section {
                if sync.syncHistory.isEmpty {
                    Text("No sync attempts recorded yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(sync.syncHistory) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Image(systemName: entry.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(entry.succeeded ? .green : .orange)
                                Text(entry.trigger)
                                    .font(.headline)
                                Spacer()
                                Text(entry.timestamp, format: .dateTime.month().day().hour().minute())
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Text(entry.message)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text("\(entry.changes) changes · \(entry.durationMs) ms")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            } header: {
                Text("Recent Sync Attempts (\(sync.syncHistory.count))")
            }

            if !sync.syncHistory.isEmpty {
                Section {
                    Button("Clear History", role: .destructive) {
                        sync.clearDiagnostics()
                    }
                }
            }
        }
        .navigationTitle("Sync Diagnostics")
    }
}
