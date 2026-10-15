import Foundation
import Observation

@MainActor
@Observable
final class SyncManager {
    static let shared = SyncManager()
    var isSyncing = false
    var syncProgress = ""
    var estimates: WellnessEstimates?
    private var syncRequested = false
    private var activeSync: Task<Void, Error>?
    private let session: URLSession
    private let storeFile: URL
    private let token: @MainActor () throws -> String?

    init(session: URLSession = .shared, storeFile: URL = URL.applicationSupportDirectory.appending(path: "Sync/state.json"),
         token: @escaping @MainActor () throws -> String? = { try AppSettings.shared.authToken }) {
        self.token = token
        self.session = session
        self.storeFile = storeFile
    }

    func syncNow() async throws {
        if let activeSync {
            syncRequested = true
            return try await activeSync.value
        }
        let task = Task {
            repeat {
                syncRequested = false
                try await performSync()
            } while syncRequested
        }
        activeSync = task
        defer { activeSync = nil }
        try await task.value
    }

    private func performSync() async throws {
        isSyncing = true
        defer { isSyncing = false; syncProgress = "" }
        let settings = AppSettings.shared
        do {
            guard settings.canSync else { throw SyncError.notConfigured }
            guard !settings.enabledMetrics.isEmpty else { throw SyncError.noMetrics }
            syncProgress = "Estimating stress and energy…"
            let samples = try await HealthKitManager.shared.estimateSamples()
            let sleepGoal = settings.sleepGoal
            let snapshot = await Task.detached(priority: .utility) {
                WellnessCalculator.calculate(samples, sleepGoal: sleepGoal)
            }.value
            estimates = snapshot
            var slackError: (any Error)?
            if settings.slackEnabled {
                syncProgress = "Updating Slack…"
                do { try await SlackSyncManager.shared.update(snapshot) }
                catch { slackError = error }
            }
            guard let endpoint = settings.endpoint else {
                if let slackError { throw slackError }
                settings.lastSyncDate = Date()
                settings.lastSyncStatus = SlackSyncManager.shared.statusMessage
                return
            }
            let store = try SyncStore(file: storeFile)
            try store.prepare(for: endpoint)
            if let pending = store.pending,
               pending.endpoint != endpoint || !pending.metrics.isSubset(of: settings.enabledMetrics) {
                try store.discardPending()
            }
            var count = 0
            if let pending = store.pending {
                let payload = try JSONDecoder().decode(SyncPayload.self, from: pending.body)
                count = payload.samples.count + payload.deletedSamples.count
            }
            syncProgress = "Sending queued data…"
            try await deliverPending(store)
            guard HealthKitManager.shared.isAvailable else { throw SyncError.unavailable }
            for metric in HealthKitManager.shared.enabledMetrics {
                var hasMore = true
                while hasMore {
                    try Task.checkCancellation()
                    guard settings.endpoint == endpoint,
                          settings.enabledMetrics.contains(metric.rawValue) else { break }
                    syncProgress = "Reading \(metric.rawValue)…"
                    let batch = try await HealthKitManager.shared.fetch(metric, anchor: store.anchor(for: metric.rawValue))
                    let changes = batch.samples.count + batch.deleted.count
                    var payload = SyncPayload.build(from: [metric.rawValue: batch.samples])
                    payload.enabledMetrics = settings.enabledMetrics.sorted()
                    payload.deletedSamples = batch.deleted.map { .init(id: $0.uuid, type: metric.rawValue) }
                    let pending = SyncStore.Pending(id: UUID(), endpoint: endpoint, metrics: [metric.rawValue],
                        body: try JSONEncoder().encode(payload),
                        anchors: [metric.rawValue: try SyncStore.archive(batch.anchor)])
                    try store.enqueue(pending)
                    if changes == 0 { try store.acknowledge() }
                    else {
                        syncProgress = "Sending \(metric.rawValue)…"
                        try await deliverPending(store)
                    }
                    count += changes
                    hasMore = changes >= 500
                }
            }
            guard settings.endpoint == endpoint else { throw CancellationError() }
            let heartbeat = SyncPayload(deviceTimezone: TimeZone.current.identifier,
                syncTimestamp: ISO8601DateFormatter().string(from: Date()), samples: [],
                enabledMetrics: settings.enabledMetrics.sorted(), estimates: snapshot)
            try store.enqueue(.init(id: UUID(), endpoint: endpoint, metrics: settings.enabledMetrics,
                body: try JSONEncoder().encode(heartbeat), anchors: [:]))
            try await deliverPending(store)
            settings.lastSyncDate = Date()
            settings.lastSyncStatus = count == 0 ? "Up to date. No new readable data." : "Sent \(count) changes."
            if let slackError { throw slackError }
        } catch {
            settings.lastSyncStatus = error.localizedDescription
            throw error
        }
    }

    func deliverPending(_ store: SyncStore) async throws {
        guard let pending = store.pending else { return }
        try await upload(body: pending.body, to: pending.endpoint, id: pending.id)
        try store.acknowledge()
    }

    private func upload(body: Data, to endpoint: URL, id: UUID) async throws {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(id.uuidString, forHTTPHeaderField: "Idempotency-Key")
        if let token = try token() {
            request.setValue(token, forHTTPHeaderField: "X-Pulsewire-Token")
        }
        // Redirects must not forward health data or credentials to another endpoint.
        let (_, response) = try await session.data(for: request, delegate: NoRedirects())
        guard let http = response as? HTTPURLResponse else { throw SyncError.invalidResponse }
        guard (200...299).contains(http.statusCode) else { throw SyncError.server(http.statusCode) }
    }

    func sendTestPayload() async throws {
        guard let endpoint = AppSettings.shared.endpoint else { throw SyncError.notConfigured }
        let now = ISO8601DateFormatter().string(from: Date())
        let payload = SyncPayload(deviceTimezone: TimeZone.current.identifier, syncTimestamp: now,
            samples: [.init(type: "Steps", timestamp: now, endTimestamp: nil, value: 1234, unit: "count", metadata: ["test": "true"])])
        try await upload(body: JSONEncoder().encode(payload), to: endpoint, id: UUID())
    }
}

final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum SyncError: LocalizedError {
    case notConfigured, noMetrics, unavailable, invalidResponse
    case server(Int)

    var errorDescription: String? {
        switch self {
        case .notConfigured: "Connect Slack or enter an HTTPS webhook URL in Settings."
        case .noMetrics: "Enable at least one metric to sync."
        case .unavailable: "Health data is unavailable. Unlock your iPhone and try again."
        case .invalidResponse: "The webhook returned an invalid response."
        case .server(let code): "Webhook returned HTTP \(code). Check Settings and try again."
        }
    }
}
