import Foundation
import Observation

@MainActor
@Observable
final class AppSettings {
    static let shared = AppSettings()

    private enum Keys {
        static let webhookURL = "webhookURL"
        static let approval = "webhookApproval"
        static let connection = "webhookConnection"
        static let legacyToken = "authToken"
    }

    private let defaults: UserDefaults
    private let secrets: any SecretStore

    var slackEnabled: Bool {
        didSet { defaults.set(slackEnabled, forKey: "slackEnabled") }
    }

    var sleepGoal: Double {
        didSet { defaults.set(sleepGoal, forKey: "sleepGoal") }
    }

    var autoRefresh: Bool {
        didSet { defaults.set(autoRefresh, forKey: "autoRefresh") }
    }

    var canSync: Bool { isConfigured || slackEnabled }
    var slackToken: String? { get throws { try secrets.retrieve(key: "slackToken") } }

    /// The saved (reviewed or legacy) address. Change it only through `approveWebhook` or `disconnectWebhook`.
    private(set) var webhookURL: String {
        didSet { defaults.set(webhookURL, forKey: Keys.webhookURL) }
    }

    var enabledMetrics: Set<String> {
        didSet {
            defaults.set(Array(enabledMetrics), forKey: "enabledMetrics")
            reconcileApproval()
        }
    }

    var lastSyncDate: Date? {
        didSet {
            if let date = lastSyncDate {
                defaults.set(date, forKey: "lastSyncDate")
            } else {
                defaults.removeObject(forKey: "lastSyncDate")
            }
        }
    }

    var lastSyncStatus: String {
        didSet {
            defaults.set(lastSyncStatus, forKey: "lastSyncStatus")
        }
    }

    var lastBackgroundSyncDate: Date? {
        didSet {
            if let date = lastBackgroundSyncDate {
                defaults.set(date, forKey: "lastBackgroundSyncDate")
            } else {
                defaults.removeObject(forKey: "lastBackgroundSyncDate")
            }
        }
    }

    var pendingBackgroundSync: Bool {
        didSet {
            defaults.set(pendingBackgroundSync, forKey: "pendingBackgroundSync")
        }
    }

    /// Address of the committed Keychain connection; nil when none exists or the Keychain was unreadable at launch.
    private var connectionAddress: String?

    private var approval: WebhookApproval? {
        didSet {
            if let approval, let data = try? JSONEncoder().encode(approval) {
                defaults.set(data, forKey: Keys.approval)
            } else {
                defaults.removeObject(forKey: Keys.approval)
            }
        }
    }

    /// The saved token, for prefilling a review. Uploads use `authorizeUpload(to:metrics:)` instead.
    var authToken: String? {
        get throws {
            if let connection = try readConnection() {
                guard connection.address == webhookURL else { throw SyncError.webhookPaused }
                return connection.token
            }
            return try secrets.retrieve(key: Keys.legacyToken)
        }
    }

    /// A valid HTTPS address is saved, whether or not sharing is approved.
    var hasSavedWebhook: Bool { Self.webhookEndpoint(webhookURL) != nil }

    /// A saved address exists but nothing will be sent until the user reviews and approves it.
    var needsWebhookConsent: Bool { hasSavedWebhook && endpoint == nil }

    var isConfigured: Bool { endpoint != nil }

    /// The upload destination, only while it is approved for exactly this address and every selected metric.
    var endpoint: URL? {
        guard let url = Self.webhookEndpoint(webhookURL), let approval, !enabledMetrics.isEmpty,
              approval.address == url.absoluteString, connectionAddress == approval.address,
              approval.metrics == enabledMetrics else { return nil }
        return url
    }

    /// Validates an HTTPS webhook address, keeping its path, port and query.
    nonisolated static func webhookEndpoint(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed, encodingInvalidCharacters: false),
              url.scheme?.lowercased() == "https",
              let host = url.host(percentEncoded: false), !host.isEmpty,
              url.user(percentEncoded: true) == nil, url.password(percentEncoded: true) == nil,
              url.fragment(percentEncoded: true) == nil else { return nil }
        return url
    }

    init(defaults: UserDefaults = .standard, secrets: any SecretStore = KeychainHelper.shared) {
        self.defaults = defaults
        self.secrets = secrets
        self.autoRefresh = defaults.object(forKey: "autoRefresh") as? Bool ?? true
        self.sleepGoal = defaults.object(forKey: "sleepGoal") as? Double ?? 8
        self.slackEnabled = defaults.bool(forKey: "slackEnabled")
        self.enabledMetrics = Set(defaults.array(forKey: "enabledMetrics") as? [String] ?? [])
        self.lastSyncDate = defaults.object(forKey: "lastSyncDate") as? Date
        self.lastSyncStatus = defaults.string(forKey: "lastSyncStatus") ?? "Not synced yet"
        self.lastBackgroundSyncDate = defaults.object(forKey: "lastBackgroundSyncDate") as? Date
        self.pendingBackgroundSync = defaults.bool(forKey: "pendingBackgroundSync")
        // Installs from before approvals existed have no connection item, so they stay paused until reviewed.
        let connection = try? Self.readConnection(secrets)
        self.connectionAddress = connection?.address
        // The Keychain item is committed first, so it is the newest record of the address.
        self.webhookURL = connection?.address ?? defaults.string(forKey: Keys.webhookURL) ?? ""
        self.approval = defaults.data(forKey: Keys.approval).flatMap { try? JSONDecoder().decode(WebhookApproval.self, from: $0) }
        if defaults.string(forKey: Keys.webhookURL) != webhookURL { defaults.set(webhookURL, forKey: Keys.webhookURL) }
        // Re-apply a shrink or pause that an interrupted launch may not have saved.
        reconcileApproval()
    }

    /// Saves the reviewed address, credential and approval. Throws without changing anything
    /// unless `metrics` is non-empty and still exactly the current selection.
    func approveWebhook(url: URL, token: String, metrics: Set<String>) throws {
        guard let checked = Self.webhookEndpoint(url.absoluteString), checked.absoluteString == url.absoluteString else {
            throw WebhookConsentError.invalidAddress
        }
        guard !metrics.isEmpty else { throw WebhookConsentError.noMetrics }
        guard metrics == enabledMetrics else { throw WebhookConsentError.selectionChanged }
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            throw WebhookConsentError.invalidToken
        }
        let address = url.absoluteString
        let connection = WebhookConnection(address: address, token: trimmed.isEmpty ? nil : trimmed)
        let previous = approval
        // Withdraw first: if the app stops mid-save, it relaunches paused rather than approved for a stale pair.
        approval = nil
        do {
            try secrets.store(key: Keys.connection, value: String(decoding: JSONEncoder().encode(connection), as: UTF8.self))
        } catch {
            // A failed Keychain write leaves the previous item intact, so its approval still holds.
            approval = previous
            throw error
        }
        connectionAddress = address
        webhookURL = address
        approval = WebhookApproval(address: address, metrics: metrics)
        try? secrets.delete(key: Keys.legacyToken)
    }

    /// Stops uploads until the next review, keeping the address and token.
    func pauseWebhook() {
        approval = nil
    }

    /// Removes the approval, address and token.
    func disconnectWebhook() throws {
        approval = nil
        try secrets.delete(key: Keys.connection)
        connectionAddress = nil
        try secrets.delete(key: Keys.legacyToken)
        webhookURL = ""
    }

    /// Returns the token to send with an upload of `metrics` to `url`, or throws when that upload is not approved.
    /// The token is read from the same Keychain item as the address, so it only ever goes to the address it was saved for.
    func authorizeUpload(to url: URL, metrics: Set<String>) throws -> String? {
        guard let endpoint, endpoint.absoluteString == url.absoluteString, metrics.isSubset(of: enabledMetrics),
              let connection = try readConnection(), connection.address == url.absoluteString else {
            throw SyncError.webhookPaused
        }
        return connection.token
    }

    /// Removing metrics shrinks the grant for good; adding any metric withdraws it until the next review.
    private func reconcileApproval() {
        guard let approval else { return }
        if enabledMetrics.isEmpty || !enabledMetrics.isSubset(of: approval.metrics) {
            self.approval = nil
        } else if enabledMetrics != approval.metrics {
            self.approval = WebhookApproval(address: approval.address, metrics: enabledMetrics)
        }
    }

    private func readConnection() throws -> WebhookConnection? {
        try Self.readConnection(secrets)
    }

    private static func readConnection(_ secrets: any SecretStore) throws -> WebhookConnection? {
        guard let value = try secrets.retrieve(key: Keys.connection) else { return nil }
        return try JSONDecoder().decode(WebhookConnection.self, from: Data(value.utf8))
    }
}
