import Foundation
import Observation

@MainActor
@Observable
final class AppSettings {
    static let shared = AppSettings()
    
    var slackEnabled: Bool {
        didSet { UserDefaults.standard.set(slackEnabled, forKey: "slackEnabled") }
    }

    var sleepGoal: Double {
        didSet { UserDefaults.standard.set(sleepGoal, forKey: "sleepGoal") }
    }

    var autoRefresh: Bool {
        didSet { UserDefaults.standard.set(autoRefresh, forKey: "autoRefresh") }
    }

    var canSync: Bool { isConfigured || slackEnabled }
    var slackToken: String? { get throws { try KeychainHelper.shared.retrieve(key: "slackToken") } }

    var webhookURL: String {
        didSet {
            UserDefaults.standard.set(webhookURL, forKey: "webhookURL")
        }
    }
    
    var enabledMetrics: Set<String> {
        didSet {
            UserDefaults.standard.set(Array(enabledMetrics), forKey: "enabledMetrics")
        }
    }
    
    var lastSyncDate: Date? {
        didSet {
            if let date = lastSyncDate {
                UserDefaults.standard.set(date, forKey: "lastSyncDate")
            } else {
                UserDefaults.standard.removeObject(forKey: "lastSyncDate")
            }
        }
    }
    
    var lastSyncStatus: String {
        didSet {
            UserDefaults.standard.set(lastSyncStatus, forKey: "lastSyncStatus")
        }
    }

    var lastBackgroundSyncDate: Date? {
        didSet {
            if let date = lastBackgroundSyncDate {
                UserDefaults.standard.set(date, forKey: "lastBackgroundSyncDate")
            } else {
                UserDefaults.standard.removeObject(forKey: "lastBackgroundSyncDate")
            }
        }
    }

    var pendingBackgroundSync: Bool {
        didSet {
            UserDefaults.standard.set(pendingBackgroundSync, forKey: "pendingBackgroundSync")
        }
    }
    
    var authToken: String? { get throws { try KeychainHelper.shared.retrieve(key: "authToken") } }

    var isConfigured: Bool {
        endpoint != nil
    }
    
    var endpoint: URL? {
        guard let url = URL(string: webhookURL), url.scheme == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.fragment == nil else { return nil }
        return url
    }

    private init() {
        self.autoRefresh = UserDefaults.standard.object(forKey: "autoRefresh") as? Bool ?? true
        self.sleepGoal = UserDefaults.standard.object(forKey: "sleepGoal") as? Double ?? 8
        self.slackEnabled = UserDefaults.standard.bool(forKey: "slackEnabled")
        self.webhookURL = UserDefaults.standard.string(forKey: "webhookURL") ?? ""
        self.enabledMetrics = Set(UserDefaults.standard.array(forKey: "enabledMetrics") as? [String] ?? [])
        self.lastSyncDate = UserDefaults.standard.object(forKey: "lastSyncDate") as? Date
        self.lastSyncStatus = UserDefaults.standard.string(forKey: "lastSyncStatus") ?? "Not synced yet"
        self.lastBackgroundSyncDate = UserDefaults.standard.object(forKey: "lastBackgroundSyncDate") as? Date
        self.pendingBackgroundSync = UserDefaults.standard.bool(forKey: "pendingBackgroundSync")
    }
}
