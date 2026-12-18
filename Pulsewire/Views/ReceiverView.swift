import SwiftUI

struct ReceiverView: View {
    let setup: AssistantSetup
    @State private var token = ""
    @State private var status: ReceiverStatus?
    @State private var pending: ReceiverManagement.Action?
    @State private var busy = false
    @State private var notice: String?
    @State private var problem: String?
    @Environment(\.scenePhase) private var phase
    @State private var operation: Task<Void, Never>?

    var body: some View {
        Form {
            Section {
                Text(setup.resource.deletingLastPathComponent().deletingLastPathComponent().absoluteString)
                    .font(.headline).textSelection(.enabled)
                SecureField("Management token", text: $token)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onChange(of: token) {
                        status = nil
                        notice = nil
                        problem = nil
                    }
                Button(status == nil ? "Load Connections" : "Refresh Connections") { perform() }
                    .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).count < 32)
                if busy { ProgressView("Contacting receiver…") }
                if let notice { Label(notice, systemImage: "checkmark.circle").foregroundStyle(.secondary) }
                if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            } footer: {
                Text("Verify the address before entering MANAGEMENT_TOKEN. It goes only to this receiver and is cleared when you leave. Never use a webhook or assistant token here.")
            }
            if let status {
                Section {
                    if status.clients.isEmpty { Text("No active OAuth connections.").foregroundStyle(.secondary) }
                    ForEach(status.clients) { client in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(client.name).font(.headline)
                            Text(client.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                            LabeledContent("Event subscriptions", value: String(client.subscriptions))
                            Button("Revoke Access", role: .destructive) { pending = .revoke(client) }
                                .buttonStyle(.borderless)
                        }
                    }
                } header: { Text("Connected assistants") } footer: {
                    Text("Direct connections using MCP_TOKEN aren’t listed. Rotate that secret on the receiver to end direct access.")
                }
                Section {
                    LabeledContent("MCP Events", value: status.eventsEnabled ? "Enabled" : "Off")
                    LabeledContent("Active subscriptions", value: String(status.subscriptions))
                    LabeledContent("Last delivery", value: timestamp(status.lastEventAt))
                    LabeledContent("Last failure", value: timestamp(status.lastFailureAt))
                    if let failure = status.lastFailureAt, failure > (status.lastEventAt ?? 0) {
                        Text("Check the callback address, allowed origins and signing configuration on your receiver.")
                            .foregroundStyle(.secondary)
                    }
                    if status.subscriptions > 0 {
                        Button("Clear All Subscriptions", role: .destructive) { pending = .clearSubscriptions }
                    }
                } header: { Text("Event delivery") } footer: {
                    Text("Includes direct and older subscriptions that may not be linked to an assistant. Dates reflect retained delivery records.")
                }
                Section {
                    Button("Erase Uploaded History", role: .destructive) { pending = .eraseHistory }
                        .disabled(AppSettings.shared.hasSavedWebhook || SyncManager.shared.isSyncing)
                } footer: {
                    Text("First choose Disconnect Webhook in Settings → Custom Webhook. Stop other uploaders too. Reconnecting can upload history again. Erasing leaves notes, assistant access and subscriptions intact.")
                }
            }
        }
        .disabled(busy)
        .navigationTitle("Manage Receiver")
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .onDisappear { close() }
        .onChange(of: phase) { if phase == .background { close() } }
        .alert(item: $pending) { action in
            Alert(title: Text(action.title + "?"), message: Text(action.detail + "\n\n" + setup.resource.absoluteString),
                  primaryButton: .destructive(Text(action.title)) { perform(action) }, secondaryButton: .cancel())
        }
    }

    private func timestamp(_ time: Double?) -> String {
        guard let time else { return "None recorded" }
        return Date(timeIntervalSince1970: time / 1000).formatted(date: .abbreviated, time: .shortened)
    }

    private func close() {
        operation?.cancel()
        operation = nil
        token = ""
        pending = nil
        status = nil
        busy = false
    }

    private func perform(_ action: ReceiverManagement.Action? = nil) {
        guard !busy else { return }
        if case .eraseHistory = action, AppSettings.shared.hasSavedWebhook || SyncManager.shared.isSyncing { return }
        let manager = ReceiverManagement(setup: setup, token: token.trimmingCharacters(in: .whitespacesAndNewlines))
        busy = true
        problem = nil
        notice = nil
        operation = Task {
            defer { if !Task.isCancelled { busy = false } }
            do {
                if let action {
                    _ = try await manager.load(action)
                    try Task.checkCancellation()
                    status = nil
                    notice = action.success
                }
                let latest = try await manager.load()
                try Task.checkCancellation()
                status = latest
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }
}

private extension ReceiverManagement.Action {
    var title: String {
        switch self {
        case .revoke: "Revoke Access"
        case .clearSubscriptions: "Clear All Subscriptions"
        case .eraseHistory: "Erase Uploaded History"
        }
    }

    var detail: String {
        switch self {
        case .revoke(let client): "Disconnect \(client.name) and remove its linked subscriptions. Copies already received by the assistant remain."
        case .clearSubscriptions: "Stop all event subscriptions and queued retries, including those belonging to other clients. Assistants retain access."
        case .eraseHistory: "Permanently delete uploaded Health readings and estimates on this server. This cannot be undone. Apple Health, local reports and third-party copies stay unchanged."
        }
    }

    var success: String {
        switch self {
        case .revoke: "Access revoked."
        case .clearSubscriptions: "Subscriptions cleared."
        case .eraseHistory: "Uploaded history erased."
        }
    }
}
