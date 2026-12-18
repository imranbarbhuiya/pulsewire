import Testing
import Foundation
import Synchronization
@testable import Pulsewire

/// In-memory stand-in for the Keychain, with switchable failures.
final class MemorySecrets: SecretStore {
    struct Unavailable: Error {}
    struct State {
        var items: [String: String] = [:]
        var failReads = false
        var failWrites = false
        var failDeletes = false
    }
    let state = Mutex(State())

    func store(key: String, value: String) throws {
        let failed = state.withLock { state -> Bool in
            if state.failWrites { return true }
            state.items[key] = value
            return false
        }
        if failed { throw Unavailable() }
    }

    func retrieve(key: String) throws -> String? {
        let (failed, value) = state.withLock { ($0.failReads, $0.items[key]) }
        if failed { throw Unavailable() }
        return value
    }

    func delete(key: String) throws {
        let failed = state.withLock { state -> Bool in
            if state.failDeletes { return true }
            state.items[key] = nil
            return false
        }
        if failed { throw Unavailable() }
    }

    subscript(key: String) -> String? {
        get { state.withLock { $0.items[key] } }
        set { state.withLock { $0.items[key] = newValue } }
    }
}

/// Isolated UserDefaults suite plus in-memory secrets; never touches the app's real settings or Keychain.
@MainActor
final class SettingsSandbox {
    let suite = "pulsewire.tests.\(UUID().uuidString)"
    let defaults: UserDefaults
    let secrets = MemorySecrets()

    init() {
        defaults = UserDefaults(suiteName: suite)!
    }

    deinit {
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    /// A fresh instance, as after a relaunch.
    func settings() -> AppSettings {
        AppSettings(defaults: defaults, secrets: secrets)
    }

    /// Settings approved for `url` with `metrics` and `token`.
    func approved(_ url: URL, metrics: Set<String>, token: String = "synthetic-token") throws -> AppSettings {
        let settings = settings()
        settings.enabledMetrics = metrics
        try settings.approveWebhook(url: url, token: token, metrics: metrics)
        return settings
    }
}

@MainActor
struct WebhookConsentTests {
    let address = URL(string: "https://receiver.example:8443/api/health?team=a")!
    let other = URL(string: "https://other.example/api/health")!

    @Test func addressValidationKeepsPathPortAndQuery() {
        #expect(AppSettings.webhookEndpoint("https://receiver.example:8443/api/health?team=a&x=1")?.absoluteString
                == "https://receiver.example:8443/api/health?team=a&x=1")
        #expect(AppSettings.webhookEndpoint("  https://receiver.example/hook \n")?.absoluteString == "https://receiver.example/hook")
        for invalid in ["", "   ", "http://receiver.example/hook", "https://", "https:///hook", "receiver.example/hook",
                        "ftp://receiver.example", "https://user:pass@receiver.example/hook", "https://user@receiver.example",
                        "https://receiver.example/hook#part", "https://receiver.example/hook#", "https://exa mple.com"] {
            #expect(AppSettings.webhookEndpoint(invalid) == nil, "\(invalid)")
        }
    }

    @Test func existingInstallStaysPausedUntilReviewed() throws {
        let sandbox = SettingsSandbox()
        sandbox.defaults.set("https://receiver.example/hook", forKey: "webhookURL")
        sandbox.defaults.set(["Steps", "Heart Rate"], forKey: "enabledMetrics")
        sandbox.secrets["authToken"] = "synthetic-legacy"
        let settings = sandbox.settings()
        #expect(settings.hasSavedWebhook)
        #expect(settings.needsWebhookConsent)
        #expect(settings.endpoint == nil)
        #expect(!settings.isConfigured)
        #expect(!settings.canSync)
        #expect(try settings.authToken == "synthetic-legacy")
        let url = try #require(URL(string: "https://receiver.example/hook"))
        #expect(throws: SyncError.self) { try settings.authorizeUpload(to: url, metrics: ["Steps"]) }

        settings.slackEnabled = true
        #expect(settings.canSync)
        #expect(settings.endpoint == nil)

        try settings.approveWebhook(url: url, token: "synthetic-legacy", metrics: ["Steps", "Heart Rate"])
        #expect(settings.endpoint == url)
        #expect(!settings.needsWebhookConsent)
        #expect(sandbox.secrets["authToken"] == nil)
        #expect(try settings.authorizeUpload(to: url, metrics: ["Steps"]) == "synthetic-legacy")
    }

    @Test func freshInstallHasNothingSaved() {
        let settings = SettingsSandbox().settings()
        #expect(!settings.hasSavedWebhook)
        #expect(!settings.needsWebhookConsent)
        #expect(settings.endpoint == nil)
        #expect(settings.webhookURL.isEmpty)
    }

    @Test func approvalPersistsAcrossRelaunch() throws {
        let sandbox = SettingsSandbox()
        _ = try sandbox.approved(address, metrics: ["Steps", "Sleep"])
        let reopened = sandbox.settings()
        #expect(reopened.endpoint == address)
        #expect(reopened.webhookURL == address.absoluteString)
        #expect(try reopened.authToken == "synthetic-token")
        #expect(try reopened.authorizeUpload(to: address, metrics: ["Steps", "Sleep"]) == "synthetic-token")
    }

    @Test func approvalRequiresTheCurrentNonEmptySelectionAndValidInput() throws {
        let sandbox = SettingsSandbox()
        let settings = sandbox.settings()
        settings.enabledMetrics = ["Steps", "Sleep"]
        #expect(throws: WebhookConsentError.selectionChanged) {
            try settings.approveWebhook(url: address, token: "", metrics: ["Steps"])
        }
        #expect(throws: WebhookConsentError.selectionChanged) {
            try settings.approveWebhook(url: address, token: "", metrics: ["Steps", "Sleep", "Heart Rate"])
        }
        #expect(throws: WebhookConsentError.invalidAddress) {
            try settings.approveWebhook(url: URL(string: "http://receiver.example/hook")!, token: "", metrics: ["Steps", "Sleep"])
        }
        #expect(throws: WebhookConsentError.invalidAddress) {
            try settings.approveWebhook(url: URL(string: "https://user:pw@receiver.example/hook")!, token: "", metrics: ["Steps", "Sleep"])
        }
        #expect(throws: WebhookConsentError.invalidToken) {
            try settings.approveWebhook(url: address, token: "synthetic\r\nX-Other: 1", metrics: ["Steps", "Sleep"])
        }
        settings.enabledMetrics = []
        #expect(throws: WebhookConsentError.noMetrics) {
            try settings.approveWebhook(url: address, token: "", metrics: [])
        }
        #expect(settings.endpoint == nil)
        #expect(!settings.hasSavedWebhook)
        #expect(sandbox.secrets.state.withLock { $0.items.isEmpty })
    }

    @Test func emptyTokenIsSavedAsNoToken() throws {
        let sandbox = SettingsSandbox()
        sandbox.secrets["authToken"] = "synthetic-legacy"
        let settings = try sandbox.approved(address, metrics: ["Steps"], token: "  ")
        #expect(try settings.authorizeUpload(to: address, metrics: ["Steps"]) == nil)
        #expect(try settings.authToken == nil)
    }

    @Test func removingAMetricShrinksTheGrantForGood() throws {
        let sandbox = SettingsSandbox()
        let settings = try sandbox.approved(address, metrics: ["Steps", "Sleep"])
        settings.enabledMetrics.remove("Sleep")
        #expect(settings.endpoint == address)
        #expect(throws: SyncError.self) { try settings.authorizeUpload(to: address, metrics: ["Steps", "Sleep"]) }
        #expect(sandbox.settings().endpoint == address)

        settings.enabledMetrics.insert("Sleep")
        #expect(settings.endpoint == nil)
        #expect(settings.needsWebhookConsent)
        settings.enabledMetrics.remove("Sleep")
        #expect(settings.endpoint == nil)
        #expect(sandbox.settings().endpoint == nil)
    }

    @Test func addingAMetricPausesUntilReviewed() throws {
        let sandbox = SettingsSandbox()
        let settings = try sandbox.approved(address, metrics: ["Steps"])
        settings.enabledMetrics.formUnion(["Heart Rate"])
        #expect(settings.endpoint == nil)
        #expect(settings.needsWebhookConsent)
        #expect(settings.hasSavedWebhook)
        let reopened = sandbox.settings()
        #expect(reopened.endpoint == nil)
        try reopened.approveWebhook(url: address, token: "synthetic-token", metrics: ["Steps", "Heart Rate"])
        #expect(reopened.endpoint == address)
    }

    @Test func removingEveryMetricWithdrawsApproval() throws {
        let sandbox = SettingsSandbox()
        let settings = try sandbox.approved(address, metrics: ["Steps"])
        settings.enabledMetrics = []
        settings.enabledMetrics = ["Steps"]
        #expect(settings.endpoint == nil)
    }

    @Test func pauseKeepsAddressAndToken() throws {
        let sandbox = SettingsSandbox()
        let settings = try sandbox.approved(address, metrics: ["Steps"])
        settings.pauseWebhook()
        #expect(settings.endpoint == nil)
        #expect(settings.needsWebhookConsent)
        #expect(settings.webhookURL == address.absoluteString)
        #expect(try settings.authToken == "synthetic-token")
        #expect(throws: SyncError.self) { try settings.authorizeUpload(to: address, metrics: ["Steps"]) }
        let reopened = sandbox.settings()
        #expect(reopened.endpoint == nil)
        #expect(reopened.hasSavedWebhook)
    }

    @Test func disconnectClearsEverything() throws {
        let sandbox = SettingsSandbox()
        let settings = try sandbox.approved(address, metrics: ["Steps"])
        sandbox.secrets["authToken"] = "synthetic-legacy"
        try settings.disconnectWebhook()
        #expect(settings.endpoint == nil)
        #expect(!settings.hasSavedWebhook)
        #expect(!settings.needsWebhookConsent)
        #expect(settings.webhookURL.isEmpty)
        #expect(try settings.authToken == nil)
        #expect(sandbox.secrets.state.withLock { $0.items.isEmpty })
        let reopened = sandbox.settings()
        #expect(!reopened.hasSavedWebhook)
        #expect(reopened.endpoint == nil)
    }

    @Test func failedDisconnectLeavesSharingPaused() throws {
        let sandbox = SettingsSandbox()
        let settings = try sandbox.approved(address, metrics: ["Steps"])
        sandbox.secrets.state.withLock { $0.failDeletes = true }
        #expect(throws: MemorySecrets.Unavailable.self) { try settings.disconnectWebhook() }
        #expect(settings.endpoint == nil)
        #expect(sandbox.settings().endpoint == nil)
        sandbox.secrets.state.withLock { $0.failDeletes = false }
        try settings.disconnectWebhook()
        #expect(!settings.hasSavedWebhook)
    }

    @Test func failedSaveKeepsThePreviousApproval() throws {
        let sandbox = SettingsSandbox()
        let settings = try sandbox.approved(address, metrics: ["Steps"])
        sandbox.secrets.state.withLock { $0.failWrites = true }
        #expect(throws: MemorySecrets.Unavailable.self) {
            try settings.approveWebhook(url: other, token: "synthetic-new", metrics: ["Steps"])
        }
        #expect(settings.endpoint == address)
        #expect(try settings.authorizeUpload(to: address, metrics: ["Steps"]) == "synthetic-token")
        #expect(sandbox.settings().endpoint == address)
    }

    @Test func interruptedAddressChangeRelaunchesPausedWithoutForwardingTheToken() throws {
        let sandbox = SettingsSandbox()
        _ = try sandbox.approved(address, metrics: ["Steps"])
        // Simulate a stop after the Keychain commit for a new address but before the approval was saved.
        let json = try JSONEncoder().encode(WebhookConnection(address: other.absoluteString, token: "synthetic-new"))
        sandbox.secrets["webhookConnection"] = String(decoding: json, as: UTF8.self)
        let reopened = sandbox.settings()
        #expect(reopened.webhookURL == other.absoluteString)
        #expect(reopened.endpoint == nil)
        #expect(reopened.needsWebhookConsent)
        #expect(throws: SyncError.self) { try reopened.authorizeUpload(to: address, metrics: ["Steps"]) }
        #expect(throws: SyncError.self) { try reopened.authorizeUpload(to: other, metrics: ["Steps"]) }
    }

    @Test func changingTheTokenSendsOnlyTheNewOne() throws {
        let sandbox = SettingsSandbox()
        let settings = try sandbox.approved(address, metrics: ["Steps"], token: "synthetic-first")
        try settings.approveWebhook(url: address, token: "synthetic-second", metrics: ["Steps"])
        #expect(try settings.authorizeUpload(to: address, metrics: ["Steps"]) == "synthetic-second")
    }

    @Test func changingTheAddressRevokesTheOldOne() throws {
        let sandbox = SettingsSandbox()
        let settings = try sandbox.approved(address, metrics: ["Steps"])
        try settings.approveWebhook(url: other, token: "synthetic-other", metrics: ["Steps"])
        #expect(settings.endpoint == other)
        #expect(throws: SyncError.self) { try settings.authorizeUpload(to: address, metrics: ["Steps"]) }
        #expect(try settings.authorizeUpload(to: other, metrics: ["Steps"]) == "synthetic-other")
    }

    @Test func unreadableKeychainAtLaunchStaysPaused() throws {
        let sandbox = SettingsSandbox()
        _ = try sandbox.approved(address, metrics: ["Steps"])
        sandbox.secrets.state.withLock { $0.failReads = true }
        let locked = sandbox.settings()
        #expect(locked.endpoint == nil)
        #expect(locked.hasSavedWebhook)
        sandbox.secrets.state.withLock { $0.failReads = false }
        // The approval itself was kept, so the next launch resumes.
        #expect(sandbox.settings().endpoint == address)
    }

    @Test func tamperedApprovalForAnotherAddressIsIgnored() throws {
        let sandbox = SettingsSandbox()
        _ = try sandbox.approved(address, metrics: ["Steps"])
        let forged = try JSONEncoder().encode(WebhookApproval(address: other.absoluteString, metrics: ["Steps"]))
        sandbox.defaults.set(forged, forKey: "webhookApproval")
        sandbox.defaults.set(other.absoluteString, forKey: "webhookURL")
        let reopened = sandbox.settings()
        #expect(reopened.webhookURL == address.absoluteString)
        #expect(reopened.endpoint == nil)
        #expect(throws: SyncError.self) { try reopened.authorizeUpload(to: other, metrics: ["Steps"]) }
    }
}

extension WebhookConsentTests {
    @Test func reviewNeverPrefillsATokenForAnotherAddressAfterUnlock() throws {
        let sandbox = SettingsSandbox()
        _ = try sandbox.approved(address, metrics: ["Steps"])
        sandbox.secrets.state.withLock { $0.failReads = true }
        sandbox.defaults.set(other.absoluteString, forKey: "webhookURL")
        let locked = sandbox.settings()
        sandbox.secrets.state.withLock { $0.failReads = false }
        #expect(locked.webhookURL == other.absoluteString)
        #expect(throws: SyncError.self) { try locked.authToken }
    }

    @Test func historyDisclosureMatchesTheActualHealthQuery() {
        let now = Date(timeIntervalSince1970: 1_700_006_400)
        for metric in HealthMetric.allCases {
            let days = HealthKitManager.initialBackfillDays(for: metric)
            #expect(days == ([HealthMetric.heartRate, .steps, .activeEnergy, .exerciseMinutes].contains(metric) ? 30 : 90))
            #expect(HealthKitManager.initialBackfillStart(for: metric, now: now) == now - Double(days * 86_400))
        }
    }
}
