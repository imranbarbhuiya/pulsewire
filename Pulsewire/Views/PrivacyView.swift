import SwiftUI

struct PrivacyPolicyView: View {
    static let policy: String? = Bundle.main.url(forResource: "PRIVACY", withExtension: "md")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let policy = Self.policy {
                    ForEach(Array(policy.components(separatedBy: "\n\n").enumerated()), id: \.offset) { _, paragraph in
                        if paragraph.hasPrefix("## ") {
                            Text(String(paragraph.dropFirst(3))).font(.headline)
                                .accessibilityAddTraits(.isHeader).padding(.top, 6)
                        } else if !paragraph.hasPrefix("# ") {
                            Text(paragraph)
                        }
                    }
                }
                Link("View policy on GitHub", destination: URL(string: "https://github.com/imranbarbhuiya/pulsewire/blob/main/PRIVACY.md")!)
            }
            .textSelection(.enabled).padding()
        }
        .navigationTitle("Privacy Policy")
    }
}

struct PrivacyView: View {
    @State private var sync = SyncManager.shared
    @State private var settings = AppSettings.shared
    @State private var confirming = false
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                NavigationLink { PrivacyPolicyView() } label: {
                    Label("Privacy Policy", systemImage: "hand.raised")
                }
                NavigationLink { MetricsView() } label: {
                    Label("Health Metrics", systemImage: "heart.text.square")
                }
            } footer: {
                Text("Pulsewire reads the Health categories you choose. Change existing permissions in Apple Health.")
            }
            Section {
                if !settings.canSync {
                    Toggle("Refresh on Open", isOn: $settings.autoRefresh)
                }
                if let date = sync.report?.history?.asOf {
                    LabeledContent("Last report", value: date.formatted(date: .abbreviated, time: .shortened))
                }
                Button("Clear Cached Report", role: .destructive) { confirming = true }
                    .disabled(sync.isSyncing || sync.report == nil)
                if let message { Text(message).foregroundStyle(.secondary) }
            } header: {
                Text("On this iPhone")
            } footer: {
                Text(settings.canSync ? "The next sync rebuilds the report. Disconnect sharing destinations in Settings to stop syncing." : "Opening the app refreshes reports over 15 minutes old or from a previous day when enabled. Clearing the report pauses automatic local refresh.")
            }
            Section {
                NavigationLink { AssistantView() } label: {
                    Label("Assistants & MCP", systemImage: "network")
                }
                NavigationLink { SyncDiagnosticsView() } label: {
                    Label("Sync Diagnostics", systemImage: "stethoscope")
                }
            } footer: {
                Text("Open Assistants & MCP and enter the receiver address to manage access or erase uploads. Clear sync logs in Diagnostics. To delete private entries, open Insights → Journal & habits.")
            }
        }
        .navigationTitle("Privacy & Data")
        .confirmationDialog("Clear the report and shared summary?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Clear Cached Report", role: .destructive) {
                do {
                    try sync.eraseCachedReport()
                    if !settings.canSync { settings.autoRefresh = false }
                    message = "Cached report cleared."
                } catch { message = "Couldn’t clear the report. Unlock the phone and try again after syncing." }
            }
        } message: {
            Text("Apple Health, your journal, sync queue and remote copies stay intact. The widget and Watch clear on their next update.")
        }
    }
}
