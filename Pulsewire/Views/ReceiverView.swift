import SwiftUI
import Security

struct ReceiverView: View {
    let setup: AssistantSetup
    @State private var token = ""
    @State private var hasSavedToken = false
    @State private var status: ReceiverStatus?
    @State private var pending: ReceiverManagement.Action?
    @State private var editing: AccessEditor?
    @State private var needsRefresh = false
    @State private var approvalExpiry: Double?

    private struct AccessEditor: Identifiable {
        let grant: AssistantGrant?
        var id: String { grant?.id ?? "create" }
    }
    @State private var busy = false
    @State private var notice: String?
    @State private var problem: String?
    @Environment(\.scenePhase) private var phase
    @State private var operation: Task<Void, Never>?

    init(setup: AssistantSetup) {
        self.setup = setup
        let saved = try? KeychainHelper.shared.retrieve(key: Self.managementTokenKey(for: setup))
        _token = State(initialValue: saved ?? "")
        _hasSavedToken = State(initialValue: saved != nil)
    }

    var body: some View {
        Form {
            Section {
                Text(setup.resource.deletingLastPathComponent().deletingLastPathComponent().absoluteString)
                    .font(.headline).textSelection(.enabled)
                SecureField("Management token", text: $token)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onChange(of: token) {
                        status = nil
                        approvalExpiry = nil
                        notice = nil
                        problem = nil
                    }
                if hasSavedToken {
                    Button("Forget saved token", role: .destructive) { forgetSavedToken() }
                }
                Button(status == nil ? "Load Connections" : "Refresh Connections") { perform() }
                    .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).count < 32)
                if busy { ProgressView("Contacting receiver…") }
                if let notice { Label(notice, systemImage: "checkmark.circle").foregroundStyle(.secondary) }
                if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            } footer: {
                Text("Verify the address before entering MANAGEMENT_TOKEN. It is saved only in this iPhone’s Keychain, never synced or backed up. Use Forget saved token to remove it. Never use a webhook or assistant token here.")
            }
            if let status {
                if let grants = status.grants {
                    Section {
                        Button("Copy Sign-In Code", systemImage: "person.badge.key") { copyApproval() }
                        if let approvalExpiry {
                            Text("Copied for one minute. The code expires at " + AssistantGrant.date(approvalExpiry) + ".")
                                .foregroundStyle(.secondary)
                        }
                    } header: { Text("Approve in a browser") } footer: {
                        Text("Paste this code only on this receiver’s OAuth page. It can approve any one connection within five minutes. Creating another code cancels the previous one.")
                    }
                    Section {
                        Button("Create Assistant Key", systemImage: "key.badge.plus") {
                            editing = AccessEditor(grant: nil)
                        }
                        if grants.isEmpty { Text("No active connections.").foregroundStyle(.secondary) }
                        ForEach(grants) { grant in
                            Button {
                                editing = AccessEditor(grant: grant)
                            } label: {
                                GrantRow(grant: grant)
                            }
                            .buttonStyle(.plain)
                            .swipeActions {
                                Button("Revoke", role: .destructive) { pending = .revokeGrant(grant) }
                            }
                        }
                    } header: { Text("Connected assistants") } footer: {
                        Text("Open a connection to review, reduce or revoke access. For assistants without OAuth, create a separate key for each one.")
                    }
                } else {
                    Section {
                        ForEach(status.clients) { client in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(client.name).font(.headline)
                                Text(client.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                                LabeledContent("Event subscriptions", value: String(client.subscriptions))
                                Button("Revoke Access", role: .destructive) { pending = .revoke(client) }
                                    .buttonStyle(.borderless)
                            }
                        }
                        Label("Update the receiver to choose permissions. This version grants full access. Shared MCP_TOKEN connections are hidden and require a token change on the server.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    } header: { Text("Older receiver") }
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
                    Text("Clearing subscriptions stops queued events. Past delivery dates remain visible.")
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
        .onAppear { restoreSavedToken() }
        .onDisappear { close() }
        .onChange(of: phase) { if phase == .background { close() } }
        .sheet(item: $editing, onDismiss: {
            if needsRefresh, !token.isEmpty {
                needsRefresh = false
                status = nil
                perform()
            }
        }) { editor in
            if let status, !token.isEmpty {
                AssistantAccessView(
                    manager: ReceiverManagement(setup: setup, token: token.trimmingCharacters(in: .whitespacesAndNewlines)),
                    grant: editor.grant,
                    origins: status.eventOrigins ?? [],
                    onChange: { needsRefresh = true }
                )
            }
        }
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
        hasSavedToken = false
        pending = nil
        editing = nil
        needsRefresh = false
        approvalExpiry = nil
        status = nil
        busy = false
    }

    static func managementTokenKey(for setup: AssistantSetup) -> String {
        "receiverManagementToken." + setup.resource.absoluteString
    }

    private func restoreSavedToken() {
        let saved = try? KeychainHelper.shared.retrieve(key: Self.managementTokenKey(for: setup))
        token = saved ?? ""
        hasSavedToken = saved != nil
    }

    private func forgetSavedToken() {
        do {
            try KeychainHelper.shared.delete(key: Self.managementTokenKey(for: setup))
            token = ""
            hasSavedToken = false
            status = nil
            approvalExpiry = nil
            notice = nil
            problem = nil
        } catch {
            problem = "Couldn’t forget the saved token. Unlock your iPhone and try again."
        }
    }

    private func copyApproval() {
        guard !busy else { return }
        let manager = ReceiverManagement(setup: setup, token: token.trimmingCharacters(in: .whitespacesAndNewlines))
        busy = true
        problem = nil
        approvalExpiry = nil
        operation = Task {
            defer { if !Task.isCancelled { busy = false } }
            do {
                let result = try await manager.approval()
                try Task.checkCancellation()
                UIPasteboard.general.setItems([["public.utf8-plain-text": result.code]],
                    options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)])
                approvalExpiry = result.expiresAt
                UIAccessibility.post(notification: .announcement, argument: "Sign-in code copied")
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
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
                if !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    do {
                        try KeychainHelper.shared.store(
                            key: Self.managementTokenKey(for: setup),
                            value: token.trimmingCharacters(in: .whitespacesAndNewlines),
                            accessibility: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                        )
                        hasSavedToken = true
                    } catch {
                        problem = "Connections loaded, but the token could not be saved to Keychain."
                    }
                }
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }
}

private extension ReceiverManagement.Action {
    var title: String {
        switch self {
        case .revoke, .revokeGrant: "Revoke Access"
        case .clearSubscriptions: "Clear All Subscriptions"
        case .eraseHistory: "Erase Uploaded History"
        }
    }

    var detail: String {
        switch self {
        case .revoke(let client): "Disconnect \(client.name) and remove its linked subscriptions. Copies already received by the assistant remain."
        case .revokeGrant(let grant): "Disconnect \(grant.name) and remove this connection’s subscriptions. Copies already received by the assistant remain."
        case .clearSubscriptions: "Stop all event subscriptions and queued retries, including those belonging to other clients. Assistants retain access."
        case .eraseHistory: "Permanently delete uploaded Health readings and estimates on this server. This cannot be undone. Apple Health, local reports and third-party copies stay unchanged."
        }
    }

    var success: String {
        switch self {
        case .revoke, .revokeGrant: "Access revoked."
        case .clearSubscriptions: "Subscriptions cleared."
        case .eraseHistory: "Uploaded history erased."
        }
    }
}

private struct GrantRow: View {
    let grant: AssistantGrant

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                Label(grant.name, systemImage: grant.kind == "key" ? "key" : "person.badge.shield.checkmark")
                    .font(.headline)
                if let host = grant.redirectHost {
                    Text(host).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                Text(grant.permissions.summary).font(.subheadline)
                    .foregroundStyle(grant.permissions == .full ? Color.orange : Color.accentColor)
                Text(grant.expiry).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}
