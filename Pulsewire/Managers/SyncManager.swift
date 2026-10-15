import Foundation
import HealthKit

@MainActor
class SyncManager: ObservableObject {
    static let shared = SyncManager()
    
    @Published var isSyncing = false
    @Published var syncProgress: String = ""
    
    private let outboxDirectory: URL
    private var syncTask: Task<Void, Never>?
    
    private init() {
        let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        self.outboxDirectory = documentsPath.appendingPathComponent("Outbox", isDirectory: true)
        
        try? FileManager.default.createDirectory(at: outboxDirectory, withIntermediateDirectories: true)
    }
    
    func triggerSync() async {
        guard !isSyncing else {
            print("Sync already in progress")
            return
        }
        
        syncTask?.cancel()
        syncTask = Task {
            await performSync()
        }
        
        await syncTask?.value
    }
    
    func syncNow() async {
        await triggerSync()
    }
    
    private func performSync() async {
        guard AppSettings.shared.isConfigured else {
            await updateSyncStatus("Not configured")
            return
        }
        
        isSyncing = true
        syncProgress = "Starting sync..."
        
        do {
            syncProgress = "Fetching health data..."
            
            let since = AppSettings.shared.lastSyncDate ?? Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()
            let samples = try await HealthKitManager.shared.fetchAllEnabledMetrics(since: since)
            
            if samples.isEmpty {
                syncProgress = "No new data"
                await updateSyncStatus("No new data to sync")
                try? await Task.sleep(for: .seconds(1))
                isSyncing = false
                syncProgress = ""
                return
            }
            
            syncProgress = "Building payload..."
            let payload = SyncPayload.build(from: samples)
            
            syncProgress = "Uploading to webhook..."
            try await uploadPayload(payload)
            
            AppSettings.shared.lastSyncDate = Date()
            await updateSyncStatus("Synced \(samples.values.flatMap { $0 }.count) samples")
            
            syncProgress = "Sync complete"
            try? await Task.sleep(for: .seconds(1))
            
        } catch {
            await updateSyncStatus("Sync failed: \(error.localizedDescription)")
            syncProgress = "Sync failed"
            try? await Task.sleep(for: .seconds(2))
        }
        
        isSyncing = false
        syncProgress = ""
    }
    
    private func uploadPayload(_ payload: SyncPayload) async throws {
        let settings = AppSettings.shared
        
        guard let url = URL(string: settings.webhookURL) else {
            throw SyncError.invalidURL
        }
        
        guard url.scheme == "https" else {
            throw SyncError.insecureURL
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        
        if let token = settings.authToken {
            request.setValue(token, forHTTPHeaderField: "X-Pulsewire-Token")
        }
        
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        request.httpBody = try encoder.encode(payload)
        
        let (data, response) = try await URLSession.shared.data(for: request)
        
        guard let httpResponse = response as? HTTPURLResponse else {
            throw SyncError.invalidResponse
        }
        
        guard (200...299).contains(httpResponse.statusCode) else {
            let errorBody = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw SyncError.serverError(code: httpResponse.statusCode, message: errorBody)
        }
    }
    
    func sendTestPayload() async throws {
        guard AppSettings.shared.isConfigured else {
            throw SyncError.notConfigured
        }
        
        let testPayload = createTestPayload()
        try await uploadPayload(testPayload)
    }
    
    private func createTestPayload() -> SyncPayload {
        let iso8601 = ISO8601DateFormatter()
        let now = Date()
        
        let testSamples = [
            SyncPayload.HealthSample(
                type: "Heart Rate",
                timestamp: iso8601.string(from: now.addingTimeInterval(-3600)),
                endTimestamp: nil,
                value: 72.0,
                unit: "count/min",
                metadata: nil
            ),
            SyncPayload.HealthSample(
                type: "Steps",
                timestamp: iso8601.string(from: now.addingTimeInterval(-1800)),
                endTimestamp: iso8601.string(from: now),
                value: 1234.0,
                unit: "count",
                metadata: nil
            )
        ]
        
        return SyncPayload(
            deviceTimezone: TimeZone.current.identifier,
            syncTimestamp: iso8601.string(from: now),
            dailySummaries: nil,
            samples: testSamples
        )
    }
    
    private func updateSyncStatus(_ status: String) async {
        AppSettings.shared.lastSyncStatus = status
    }
}

enum SyncError: LocalizedError {
    case invalidURL
    case insecureURL
    case invalidResponse
    case serverError(code: Int, message: String)
    case notConfigured
    
    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid webhook URL"
        case .insecureURL:
            return "Webhook URL must use HTTPS"
        case .invalidResponse:
            return "Invalid response from server"
        case .serverError(let code, let message):
            return "Server error (\(code)): \(message)"
        case .notConfigured:
            return "Webhook not configured"
        }
    }
}
