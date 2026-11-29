import SwiftUI
import UIKit

struct SettingsView: View {
    @State private var settings = AppSettings.shared
    @State private var sync = SyncManager.shared
    @State private var slackEnabled = false
    @State private var slackToken = ""
    @State private var savingSlack = false
    @State private var webhook = ""
    @State private var token = ""
    @State private var message: String?
    @State private var testing = false
    @State private var feedback = 0

    var body: some View {
        Form {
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
                                settings.enabledMetrics.formUnion([.sleepAnalysis, .heartRate, .restingHeartRate, .heartRateVariability, .heartRateVariabilityRMSSD, .steps, .activeEnergy, .exerciseMinutes, .workouts].map { (metric: HealthMetric) in metric.rawValue })
                                await HealthKitManager.shared.requestAuthorization()
                            }
                            message = "Slack settings saved. Use Sync Now to check your baseline and update your status."
                        } catch { message = error.localizedDescription }
                    }
                }
            } header: {
                Text("Slack")
            } footer: {
                Text("Publishes approximate stress and energy using sleep, heart signals and activity, with at least 7 baseline days. Your token stays in Keychain. Disconnect Welltory’s Slack integration and clear its status first. Active manual statuses are preserved.")
            }
            .disabled(sync.isSyncing || savingSlack || testing)

            Section {
                Stepper(value: $settings.sleepGoal, in: 6...10, step: 0.25) {
                    LabeledContent("Sleep Goal", value: "\(settings.sleepGoal.formatted()) hours")
                }
            } footer: {
                Text("The energy estimate compares sleep with this goal, rather than treating your usual short nights as enough sleep.")
            }

            Section {
                TextField("HTTPS Webhook URL", text: $webhook)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityLabel("Webhook URL")
                SecureField("Optional Auth Token", text: $token)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityLabel("Webhook authentication token")
                Button("Save Connection", systemImage: "checkmark") {
                    do {
                        let value = webhook.trimmingCharacters(in: .whitespacesAndNewlines)
                        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmedToken.isEmpty { try KeychainHelper.shared.delete(key: "authToken") }
                        else { try KeychainHelper.shared.store(key: "authToken", value: trimmedToken) }
                        token = trimmedToken
                        settings.webhookURL = value
                        if settings.isConfigured {
                            BackgroundSyncScheduler.scheduleRefresh()
                            Task { await HealthKitManager.shared.updateObservers() }
                        }
                        message = settings.isConfigured ? "Connection saved." : "Enter a valid HTTPS URL with a hostname."
                    } catch { message = error.localizedDescription }
                }
            } header: {
                Text("Webhook (Optional)")
            } footer: {
                Text("Your token stays in the Keychain and is sent as X-Pulsewire-Token. Changing the destination re-reads any unsent batch; previously delivered history is not resent.")
            }
            .disabled(sync.isSyncing || testing || savingSlack)

            Section {
                Button {
                    testing = true
                    Task {
                        defer { testing = false }
                        do {
                            try await sync.sendTestPayload()
                            message = "Test payload delivered. No Health data was read."
                            feedback += 1
                        } catch {
                            message = error.localizedDescription
                            feedback -= 1
                        }
                    }
                } label: {
                    if testing { ProgressView("Sending Test…") }
                    else { Label("Send Test Payload", systemImage: "paperplane") }
                }
                .disabled(!settings.isConfigured || testing || sync.isSyncing || savingSlack)
            } footer: {
                Text("Uses the saved connection to send a clearly marked, synthetic step sample.")
            }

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
            webhook = settings.webhookURL
            slackEnabled = settings.slackEnabled
            do {
                token = try settings.authToken ?? ""
                slackToken = try settings.slackToken ?? ""
            }
            catch { message = error.localizedDescription }
        }
        .alert("Connection", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) { message = nil }
        } message: { Text(message ?? "") }
        .sensoryFeedback(.success, trigger: feedback) { old, new in new > old }
        .sensoryFeedback(.error, trigger: feedback) { old, new in new < old }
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
