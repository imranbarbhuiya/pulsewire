import SwiftUI

struct HomeView: View {
    @EnvironmentObject var healthManager: HealthKitManager
    @EnvironmentObject var syncManager: SyncManager
    @StateObject private var settings = AppSettings.shared
    @State private var showingSettings = false
    
    var body: some View {
        List {
            Section {
                if !settings.isConfigured {
                    ConfigurationNeededView()
                } else {
                    SyncStatusView()
                }
            }
            
            if settings.isConfigured {
                Section {
                    SyncButton()
                }
            }
            
            Section {
                MetricsStatusView()
            }
        }
        .navigationTitle("Pulsewire")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingSettings = true
                } label: {
                    Image(systemName: "gear")
                }
            }
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView()
        }
    }
}

private struct ConfigurationNeededView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Setup Required", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.orange)
            
            Text("Configure your webhook URL in Settings to start syncing.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}

private struct SyncStatusView: View {
    @StateObject private var settings = AppSettings.shared
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Sync Status", systemImage: "arrow.triangle.2.circlepath")
                .font(.headline)
            
            if let lastSync = settings.lastSyncDate {
                Text("Last synced \(lastSync, style: .relative)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Text("Never synced")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            
            Text(settings.lastSyncStatus)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}

private struct SyncButton: View {
    @EnvironmentObject var syncManager: SyncManager
    
    var body: some View {
        Button {
            Task {
                await syncManager.syncNow()
            }
        } label: {
            HStack {
                if syncManager.isSyncing {
                    ProgressView()
                        .controlSize(.small)
                    Text(syncManager.syncProgress)
                        .foregroundStyle(.secondary)
                } else {
                    Label("Sync Now", systemImage: "arrow.clockwise")
                }
            }
            .frame(maxWidth: .infinity)
        }
        .disabled(syncManager.isSyncing)
    }
}

private struct MetricsStatusView: View {
    @StateObject private var settings = AppSettings.shared
    @EnvironmentObject var healthManager: HealthKitManager
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Health Metrics", systemImage: "heart.text.square.fill")
                .font(.headline)
            
            if settings.enabledMetrics.isEmpty {
                Text("No metrics enabled. Enable metrics in Settings.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Text("\(settings.enabledMetrics.count) metric\(settings.enabledMetrics.count == 1 ? "" : "s") enabled")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                
                if !healthManager.isAuthorized {
                    Text("Health access not granted")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

#Preview {
    NavigationStack {
        HomeView()
            .environmentObject(HealthKitManager.shared)
            .environmentObject(SyncManager.shared)
    }
}
