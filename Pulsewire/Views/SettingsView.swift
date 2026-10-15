import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var settings = AppSettings.shared
    @EnvironmentObject var healthManager: HealthKitManager
    @EnvironmentObject var syncManager: SyncManager
    
    @State private var webhookURL: String = ""
    @State private var authToken: String = ""
    @State private var showingTestAlert = false
    @State private var testResult: Result<Void, Error>?
    
    var body: some View {
        NavigationStack {
            Form {
                webhookSection
                metricsSection
                testSection
                aboutSection
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .onAppear {
                webhookURL = settings.webhookURL
                authToken = settings.authToken ?? ""
            }
            .alert("Test Result", isPresented: $showingTestAlert) {
                Button("OK") { testResult = nil }
            } message: {
                if let result = testResult {
                    switch result {
                    case .success:
                        Text("Test payload sent successfully!")
                    case .failure(let error):
                        Text("Test failed: \(error.localizedDescription)")
                    }
                }
            }
        }
    }
    
    private var webhookSection: some View {
        Section {
            TextField("https://example.com/webhook", text: $webhookURL)
                .textContentType(.URL)
                .keyboardType(.URL)
                .autocapitalization(.none)
                .onChange(of: webhookURL) { _, newValue in
                    settings.webhookURL = newValue
                }
            
            SecureField("Optional Auth Token", text: $authToken)
                .textContentType(.password)
                .onChange(of: authToken) { _, newValue in
                    settings.authToken = newValue.isEmpty ? nil : newValue
                }
        } header: {
            Text("Webhook Configuration")
        } footer: {
            Text("Data will be sent via HTTPS POST to this URL. The auth token, if provided, will be sent as the X-Pulsewire-Token header.")
        }
    }
    
    private var metricsSection: some View {
        Section {
            ForEach(HealthMetric.allCases) { metric in
                Toggle(isOn: Binding(
                    get: { settings.enabledMetrics.contains(metric.rawValue) },
                    set: { enabled in
                        if enabled {
                            settings.enabledMetrics.insert(metric.rawValue)
                            Task {
                                await healthManager.requestAuthorization(for: [metric])
                            }
                        } else {
                            settings.enabledMetrics.remove(metric.rawValue)
                            healthManager.disableBackgroundDelivery(for: metric)
                        }
                    }
                )) {
                    Label(metric.rawValue, systemImage: metric.sfSymbol)
                }
            }
        } header: {
            Text("Health Metrics")
        } footer: {
            Text("Enable the metrics you want to sync. Pulsewire will request read-only access to these data types.")
        }
    }
    
    private var testSection: some View {
        Section {
            Button {
                Task {
                    do {
                        try await syncManager.sendTestPayload()
                        testResult = .success(())
                    } catch {
                        testResult = .failure(error)
                    }
                    showingTestAlert = true
                }
            } label: {
                Label("Send Test Payload", systemImage: "paperplane.fill")
            }
            .disabled(!settings.isConfigured)
        } footer: {
            Text("Sends a test payload with fake data to verify your webhook configuration.")
        }
    }
    
    private var aboutSection: some View {
        Section {
            LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0")
            
            Link(destination: URL(string: "https://github.com")!) {
                Label("Source Code", systemImage: "chevron.left.forwardslash.chevron.right")
            }
        } header: {
            Text("About")
        } footer: {
            Text("Pulsewire is a privacy-first health sync tool. No data is collected, tracked, or shared with third parties. All data goes directly to your configured webhook.")
        }
    }
}

#Preview {
    SettingsView()
        .environmentObject(HealthKitManager.shared)
        .environmentObject(SyncManager.shared)
}
