import SwiftUI

struct SettingsView: View {
    @State private var settings = AppSettings.shared
    @State private var sync = SyncManager.shared
    @State private var webhook = ""
    @State private var token = ""
    @State private var message: String?
    @State private var testing = false
    @State private var feedback = 0

    var body: some View {
        Form {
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
                        if token.isEmpty { try KeychainHelper.shared.delete(key: "authToken") }
                        else { try KeychainHelper.shared.store(key: "authToken", value: token) }
                        settings.webhookURL = value
                        message = settings.isConfigured ? "Connection saved." : "Enter a valid HTTPS URL with a hostname."
                    } catch { message = error.localizedDescription }
                }
            } header: {
                Text("Connection")
            } footer: {
                Text("Your token stays in the Keychain and is sent as X-Pulsewire-Token. Changing the destination re-reads any unsent batch; previously delivered history is not resent.")
            }
            .disabled(sync.isSyncing || testing)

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
                .disabled(!settings.isConfigured || testing || sync.isSyncing)
            } footer: {
                Text("Uses the saved connection to send a clearly marked, synthetic step sample.")
            }
        }
        .navigationTitle("Settings")
        .task {
            webhook = settings.webhookURL
            do { token = try settings.authToken ?? "" }
            catch { message = error.localizedDescription }
        }
        .alert("Connection", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) { message = nil }
        } message: { Text(message ?? "") }
        .sensoryFeedback(.success, trigger: feedback) { old, new in new > old }
        .sensoryFeedback(.error, trigger: feedback) { old, new in new < old }
    }
}
