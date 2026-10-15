import Foundation
import Combine

@MainActor
class AppSettings: ObservableObject {
    static let shared = AppSettings()
    
    @Published var webhookURL: String {
        didSet {
            UserDefaults.standard.set(webhookURL, forKey: "webhookURL")
        }
    }
    
    @Published var enabledMetrics: Set<String> {
        didSet {
            UserDefaults.standard.set(Array(enabledMetrics), forKey: "enabledMetrics")
        }
    }
    
    @Published var lastSyncDate: Date? {
        didSet {
            if let date = lastSyncDate {
                UserDefaults.standard.set(date, forKey: "lastSyncDate")
            } else {
                UserDefaults.standard.removeObject(forKey: "lastSyncDate")
            }
        }
    }
    
    @Published var lastSyncStatus: String {
        didSet {
            UserDefaults.standard.set(lastSyncStatus, forKey: "lastSyncStatus")
        }
    }
    
    var authToken: String? {
        get { KeychainHelper.shared.retrieve(key: "authToken") }
        set {
            if let token = newValue, !token.isEmpty {
                KeychainHelper.shared.store(key: "authToken", value: token)
            } else {
                KeychainHelper.shared.delete(key: "authToken")
            }
        }
    }
    
    var isConfigured: Bool {
        !webhookURL.isEmpty && webhookURL.hasPrefix("https://")
    }
    
    private init() {
        self.webhookURL = UserDefaults.standard.string(forKey: "webhookURL") ?? ""
        self.enabledMetrics = Set(UserDefaults.standard.array(forKey: "enabledMetrics") as? [String] ?? [])
        self.lastSyncDate = UserDefaults.standard.object(forKey: "lastSyncDate") as? Date
        self.lastSyncStatus = UserDefaults.standard.string(forKey: "lastSyncStatus") ?? "Not synced yet"
    }
}
