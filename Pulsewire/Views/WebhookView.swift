import SwiftUI

/// The confirmation is a snapshot. Editing a draft never changes where the app syncs.
private struct WebhookReview: Identifiable {
    let id = UUID()
    let url: URL
    let token: String
    let metrics: Set<String>

    var history: [Int: [String]] {
        Dictionary(grouping: metrics.sorted()) { name in
            HealthMetric(rawValue: name).map(HealthKitManager.initialBackfillDays(for:)) ?? 0
        }
    }
}

struct WebhookView: View {
    private enum Field { case address, token }
    @FocusState private var focused: Field?
    @State private var settings = AppSettings.shared
    @State private var sync = SyncManager.shared
    @State private var address = ""
    @State private var token = ""
    @State private var hasToken = false
    @State private var useSavedToken = false
    @State private var loaded = false
    @State private var testing = false
    @State private var disconnecting = false
    @State private var review: WebhookReview?
    @State private var message: String?

    private var url: URL? { AppSettings.webhookEndpoint(address) }
    private var matchesSaved: Bool {
        guard let url else { return false }
        return url.absoluteString == AppSettings.webhookEndpoint(settings.webhookURL)?.absoluteString
    }
    private var usingSavedToken: Bool { matchesSaved && hasToken && useSavedToken }
    private var unchanged: Bool { matchesSaved && (hasToken ? usingSavedToken : token.isEmpty) }

    var body: some View {
        Form {
            if let endpoint = settings.endpoint {
                Section {
                    Label {
                        Text("Uploads allowed")
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                    Text(endpoint.absoluteString).font(.footnote.monospaced()).textSelection(.enabled)
                    Button("Pause Uploads", systemImage: "pause.circle") {
                        settings.pauseWebhook()
                        refreshObservers()
                    }
                } footer: {
                    Text("Pausing stops new uploads and keeps your address, token and queue. Requests already sent can still arrive.")
                }
            } else if settings.needsWebhookConsent {
                Section {
                    Label("Uploads paused", systemImage: "pause.circle")
                } footer: {
                    Text("No new uploads will start until you review this address and allow sharing.")
                }
            }

            Section {
                TextField("https://example.com/api/health", text: $address, axis: .vertical)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityLabel("Webhook URL")
                    .focused($focused, equals: .address)
                    .onChange(of: address) { _, _ in token = "" }
                if matchesSaved && hasToken {
                    Toggle("Use Saved Token", isOn: $useSavedToken)
                }
                if !usingSavedToken {
                    SecureField("Optional Auth Token", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("Webhook authentication token")
                        .focused($focused, equals: .token)
                }
                if !address.isEmpty && url == nil {
                    Text(WebhookConsentError.invalidAddress.localizedDescription).font(.footnote)
                }
            } header: {
                Text("Destination")
            } footer: {
                Text("Use a server you trust. Keep secrets out of the URL. The token is saved in Keychain and sent to this address as X-Pulsewire-Token.")
            }
            .disabled(testing)

            Section {
                NavigationLink { MetricsView() } label: {
                    LabeledContent("Health Metrics", value: settings.enabledMetrics.count.formatted())
                }
                Button("Review Sharing", systemImage: "hand.raised") {
                    guard let url else { return }
                    focused = nil
                    do {
                        let credential = usingSavedToken ? try settings.authToken ?? "" : token
                        review = WebhookReview(url: url, token: credential.trimmingCharacters(in: .whitespacesAndNewlines),
                                               metrics: settings.enabledMetrics)
                    } catch { message = error.localizedDescription }
                }
                .disabled(!loaded || url == nil || settings.enabledMetrics.isEmpty || sync.isSyncing || testing)
            } footer: {
                if settings.enabledMetrics.isEmpty {
                    Text("Choose at least one Health metric before reviewing.")
                } else if settings.isConfigured && !unchanged {
                    Text("Uploads still use the previously approved connection until you pause or approve changes.")
                } else {
                    Text("Adding a metric pauses uploads until you review the new selection. Removing one stops sharing it.")
                }
            }

            if settings.isConfigured && unchanged {
                Section {
                    Button {
                        testing = true
                        Task {
                            defer { testing = false }
                            do {
                                try await sync.sendTestPayload()
                                message = "Test delivered. No Health readings were used."
                            } catch { message = error.localizedDescription }
                        }
                    } label: {
                        if testing { ProgressView("Sending Test…") }
                        else { Label("Send Test Payload", systemImage: "paperplane") }
                    }
                    .disabled(testing || sync.isSyncing)
                } footer: {
                    Text("Sends a fictional step count marked as a test, the time and your time zone to the approved address.")
                }
            }
            if !settings.webhookURL.isEmpty || hasToken || sync.hasPendingBatch {
                Section {
                    Button("Disconnect Webhook", role: .destructive) { disconnecting = true }
                        .disabled(sync.isSyncing || testing)
                } footer: {
                    Text("Disconnecting removes the saved connection and pending uploads from this iPhone. It leaves past uploads and assistant access in place.")
                }
            }
        }
        .privacySensitive()
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Custom Webhook")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if !loaded { loadSavedConnection() } }
        .sheet(item: $review) { request in
            WebhookConsentView(request: request) {
                try settings.approveWebhook(url: request.url, token: request.token, metrics: request.metrics)
                loadSavedConnection()
                refreshObservers()
            }
        }
        .confirmationDialog("Disconnect this webhook?", isPresented: $disconnecting, titleVisibility: .visible) {
            Button("Disconnect Webhook", role: .destructive) {
                settings.pauseWebhook()
                refreshObservers()
                do {
                    try sync.discardOutbox()
                    try settings.disconnectWebhook()
                    loadSavedConnection()
                } catch {
                    message = "Uploads paused. Couldn’t erase the full connection. Unlock this iPhone and try disconnecting again."
                }
            }
        } message: {
            Text("Remove the address, token, queued uploads and sync progress. Connecting again can resend history.")
        }
        .alert("Custom Webhook", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(message ?? "") }
    }

    private func loadSavedConnection() {
        address = settings.webhookURL
        token = ""
        do {
            hasToken = try settings.authToken?.isEmpty == false
            useSavedToken = hasToken
            loaded = true
        } catch {
            message = "Couldn’t read the saved token. Unlock this iPhone and reopen Custom Webhook."
        }
    }

    private func refreshObservers() {
        Task { await HealthKitManager.shared.updateObservers() }
    }
}

private struct WebhookConsentView: View {
    let request: WebhookReview
    let approve: () throws -> Void
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(request.url.host(percentEncoded: true) ?? "").font(.headline)
                    Text(request.url.absoluteString).font(.footnote.monospaced()).textSelection(.enabled)
                    LabeledContent("Authentication token", value: request.token.isEmpty ? "None" : "Included")
                } header: {
                    Text("Send to")
                } footer: {
                    Text("Anyone with access to this server may be able to read and retain your data. Verify the entire address.")
                }
                Section {
                    let history = request.history
                    ForEach(history.keys.sorted(), id: \.self) { days in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(history[days, default: []].joined(separator: ", "))
                            if days > 0 {
                                Text("Up to \(days) days").font(.subheadline).foregroundStyle(.secondary)
                            } else {
                                Text("Unavailable").font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Initial Health history (\(request.metrics.count) selected)")
                }
                Section("Uploads can include") {
                    Text("Values, units, times, sample and deletion IDs, sources, motion, workout details, selected categories and time zone.")
                    Text("Available estimates and context, including stress, energy, readiness, sleep, heart trends, training load and vital signs. Your journal stays on this iPhone.")
                }
                Section {
                    Text("Uploads can run automatically in the background, including queued changes. Changing the address can resend history.")
                    Text("Pause or disconnect in Settings → Custom Webhook. Contact the server operator to delete past uploads.")
                } header: {
                    Text("Ongoing access")
                }
                Section {
                    Button("Allow Webhook Uploads") {
                        do {
                            try approve()
                            dismiss()
                        } catch {
                            self.error = error.localizedDescription
                        }
                    }
                    .disabled(SyncManager.shared.isSyncing || request.metrics != AppSettings.shared.enabledMetrics)
                }
            }
            .privacySensitive()
            .navigationTitle("Review Sharing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
            }
            .alert("Couldn’t allow uploads", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
    }
}
