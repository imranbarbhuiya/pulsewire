import Foundation
import HealthKit
import Observation
import UIKit

enum SyncTrigger: Sendable {
    case manual
    case foreground
    case healthObserver
    case protectedDataAvailable
    case backgroundRefresh
    case backgroundProcessing
    case shortcut

    var isBackground: Bool {
        switch self {
        case .healthObserver, .protectedDataAvailable, .backgroundRefresh, .backgroundProcessing:
            true
        case .manual, .foreground, .shortcut:
            false
        }
    }

    var displayName: String {
        switch self {
        case .manual: "Manual"
        case .foreground: "Foreground"
        case .healthObserver: "HealthKit"
        case .protectedDataAvailable: "Unlock"
        case .backgroundRefresh: "BG Refresh"
        case .backgroundProcessing: "BG Processing"
        case .shortcut: "Shortcut"
        }
    }
}

struct SyncLogEntry: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let timestamp: Date
    let trigger: String
    let isBackground: Bool
    let succeeded: Bool
    let changes: Int
    let durationMs: Int
    let message: String
}

@MainActor
@Observable
final class SyncManager {
    static let shared = SyncManager()
    var isSyncing = false
    var syncProgress = ""
    private(set) var report: WellnessReport?
    var syncHistory: [SyncLogEntry] = []
    private var syncRequested = false
    private var fetchStarted = false
    private var activeSync: Task<Void, Error>?
    private let session: URLSession
    private let storeFile: URL
    private let estimatesFile: URL
    private let diagnosticsFile: URL
    private let settings: AppSettings

    init(session: URLSession = .shared, storeFile: URL = URL.applicationSupportDirectory.appending(path: "Sync/state.json"),
         settings: AppSettings? = nil) {
        self.settings = settings ?? .shared
        self.session = session
        self.storeFile = storeFile
        let dir = storeFile.deletingLastPathComponent()
        self.estimatesFile = dir.appending(path: "estimates.json")
        self.diagnosticsFile = dir.appending(path: "diagnostics.json")
        if let data = try? Data(contentsOf: estimatesFile),
           let cached = try? JSONDecoder().decode(WellnessReport.self, from: data) {
            self.report = cached
        }
        if let data = try? Data(contentsOf: diagnosticsFile),
           let cached = try? JSONDecoder().decode([SyncLogEntry].self, from: data) {
            self.syncHistory = cached
        }
    }

    var hasPendingBatch: Bool {
        (try? SyncStore(file: storeFile).pending) != nil
    }

    func recordLog(trigger: SyncTrigger, succeeded: Bool, changes: Int, durationMs: Int, message: String) {
        let entry = SyncLogEntry(
            id: UUID(),
            timestamp: Date(),
            trigger: trigger.displayName,
            isBackground: trigger.isBackground,
            succeeded: succeeded,
            changes: changes,
            durationMs: max(0, durationMs),
            message: message
        )
        syncHistory.insert(entry, at: 0)
        if syncHistory.count > 25 {
            syncHistory = Array(syncHistory.prefix(25))
        }
        persistDiagnostics()
    }

    func clearDiagnostics() {
        syncHistory.removeAll()
        persistDiagnostics()
    }

    func handleObserverDelivery() async {
        guard settings.canSync, !settings.enabledMetrics.isEmpty else { return }
        do {
            try await syncNow(trigger: .healthObserver)
        } catch {
            BackgroundSyncScheduler.scheduleProcessing(earliest: 5 * 60)
            BackgroundSyncScheduler.scheduleRefresh()
        }
    }

    func syncNow(trigger: SyncTrigger = .manual) async throws {
        if let activeSync {
            if fetchStarted {
                syncRequested = true
            }
            return try await activeSync.value
        }

        var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
        let task = Task { [weak self] in
            guard let self else { return }
            if trigger == .healthObserver {
                // Coalesce bursts of HKObserverQuery callbacks on background wake into one sync pass.
                try? await Task.sleep(for: .milliseconds(250))
            }
            repeat {
                self.syncRequested = false
                self.fetchStarted = false
                try await self.performSync(trigger: trigger)
            } while self.syncRequested
        }
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "PulsewireSync") {
            task.cancel()
            if backgroundTaskID != .invalid {
                UIApplication.shared.endBackgroundTask(backgroundTaskID)
                backgroundTaskID = .invalid
            }
        }
        activeSync = task
        defer {
            activeSync = nil
            fetchStarted = false
            if backgroundTaskID != .invalid {
                UIApplication.shared.endBackgroundTask(backgroundTaskID)
            }
        }
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            // A BGTask expiration cancels this waiter. Propagate cancellation to
            // the unstructured sync task so HealthKit and network work stop too.
            task.cancel()
        }
    }

    private func performSync(trigger: SyncTrigger) async throws {
        isSyncing = true
        defer { isSyncing = false; syncProgress = "" }
        let startedAt = Date()
        var count = 0
        do {
            guard settings.canSync else { throw settings.needsWebhookConsent ? SyncError.webhookPaused : SyncError.notConfigured }
            guard !settings.enabledMetrics.isEmpty else { throw SyncError.noMetrics }

            let endpoint = settings.endpoint
            var store: SyncStore?

            // Deliver any already-queued batch FIRST; SyncStore and Keychain are accessible after first unlock,
            // so pending uploads succeed even while the iPhone screen is locked.
            if let endpoint {
                let opened = try SyncStore(file: storeFile)
                try opened.prepare(for: endpoint)
                if let payload = try opened.payloadForRetry(to: endpoint, selected: settings.enabledMetrics) {
                    count = payload.samples.count + payload.deletedSamples.count
                    syncProgress = "Sending queued data…"
                    try await deliverPending(opened)
                }
                store = opened
            }

            guard HealthKitManager.shared.isAvailable else { throw SyncError.unavailable }
            fetchStarted = true

            syncProgress = "Estimating stress and energy…"
            let selected = settings.enabledMetrics
            let snapshot = try await calculateReport().snapshot

            if let endpoint, let store {
                var bufferedSamples: [SyncPayload.HealthSample] = []
                var bufferedDeleted: [SyncPayload.DeletedSample] = []
                var bufferedAnchors: [String: Data] = [:]
                var workingAnchors: [String: HKQueryAnchor] = [:]

                func flush(includeEstimates: Bool) async throws {
                    guard !bufferedSamples.isEmpty || !bufferedDeleted.isEmpty || includeEstimates else { return }
                    guard settings.endpoint == endpoint, settings.enabledMetrics == selected else { throw CancellationError() }
                    let samplesToSend = bufferedSamples
                    let deletedToSend = bufferedDeleted
                    let enabledSnapshot = settings.enabledMetrics.sorted()
                    let timezoneId = TimeZone.current.identifier
                    let estimatesToSend = includeEstimates ? snapshot : nil
                    let body = try await Task.detached(priority: .utility) {
                        let payload = SyncPayload(
                            deviceTimezone: timezoneId,
                            syncTimestamp: ISO8601DateFormatter().string(from: Date()),
                            samples: samplesToSend.sorted { $0.timestamp < $1.timestamp },
                            enabledMetrics: enabledSnapshot,
                            estimates: estimatesToSend,
                            deletedSamples: deletedToSend
                        )
                        return try JSONEncoder().encode(payload)
                    }.value
                    guard settings.endpoint == endpoint, settings.enabledMetrics == selected else { throw CancellationError() }
                    let pending = SyncStore.Pending(
                        id: UUID(),
                        endpoint: endpoint,
                        // Every batch names the complete selection in enabledMetrics.
                        metrics: selected,
                        body: body,
                        anchors: bufferedAnchors
                    )
                    try store.enqueue(pending)
                    try await deliverPending(store)
                    bufferedSamples.removeAll(keepingCapacity: true)
                    bufferedDeleted.removeAll(keepingCapacity: true)
                    bufferedAnchors.removeAll(keepingCapacity: true)
                }

                for metric in HealthMetric.allCases where selected.contains(metric.rawValue) {
                    let existingAnchor = try store.anchor(for: metric.rawValue)
                    let backfillStart = existingAnchor == nil ? HealthKitManager.initialBackfillStart(for: metric) : nil
                    var hasMore = true
                    while hasMore {
                        try Task.checkCancellation()
                        guard settings.endpoint == endpoint,
                              settings.enabledMetrics.contains(metric.rawValue) else { break }
                        syncProgress = "Reading \(metric.rawValue)…"
                        let anchor = workingAnchors[metric.rawValue] ?? existingAnchor
                        let batch = try await HealthKitManager.shared.fetch(metric, anchor: anchor, since: backfillStart)
                        let metricName = metric.rawValue
                        let rawSamples = batch.samples
                        let rawDeleted = batch.deleted
                        let (metricSamples, metricDeleted) = await Task.detached(priority: .utility) {
                            let built = SyncPayload.build(from: [metricName: rawSamples]).samples
                            let deleted = rawDeleted.map { SyncPayload.DeletedSample(id: $0.uuid, type: metricName) }
                            return (built, deleted)
                        }.value
                        let anchorData = try SyncStore.archive(batch.anchor)
                        let changes = metricSamples.count + metricDeleted.count
                        workingAnchors[metric.rawValue] = batch.anchor

                        if changes == 0 {
                            bufferedAnchors[metric.rawValue] = anchorData
                            hasMore = false
                            continue
                        }

                        if (!bufferedSamples.isEmpty || !bufferedDeleted.isEmpty) &&
                           (bufferedSamples.count + metricSamples.count > 500 ||
                            bufferedDeleted.count + metricDeleted.count > 500) {
                            syncProgress = "Sending batch…"
                            try await flush(includeEstimates: false)
                        }

                        bufferedSamples.append(contentsOf: metricSamples)
                        bufferedDeleted.append(contentsOf: metricDeleted)
                        bufferedAnchors[metric.rawValue] = anchorData
                        count += changes
                        hasMore = changes >= 500

                        if hasMore {
                            syncProgress = "Sending \(metric.rawValue)…"
                            try await flush(includeEstimates: false)
                        }
                    }
                }

                syncProgress = "Finalizing sync…"
                try await flush(includeEstimates: true)
            }

            var slackError: (any Error)?
            guard settings.endpoint == endpoint, settings.enabledMetrics == selected else { throw CancellationError() }
            if settings.slackEnabled {
                syncProgress = "Updating Slack…"
                do { try await SlackSyncManager.shared.update(snapshot) }
                catch { slackError = error }
            }

            let now = Date()
            let durationMs = Int(now.timeIntervalSince(startedAt) * 1000)
            settings.lastSyncDate = now
            if trigger.isBackground {
                settings.lastBackgroundSyncDate = now
            }
            settings.pendingBackgroundSync = false
            BackgroundSyncScheduler.scheduleRefresh()

            if endpoint == nil {
                if let slackError { throw slackError }
                settings.lastSyncStatus = SlackSyncManager.shared.statusMessage
                recordLog(trigger: trigger, succeeded: true, changes: 0, durationMs: durationMs, message: settings.lastSyncStatus)
                return
            }

            settings.lastSyncStatus = count == 0 ? "Up to date. No new readable data." : "Sent \(count) changes."
            recordLog(trigger: trigger, succeeded: slackError == nil, changes: count, durationMs: durationMs,
                      message: slackError.map { "Webhook synced; Slack: \($0.localizedDescription)" } ?? settings.lastSyncStatus)
            if let slackError { throw slackError }
        } catch {
            let durationMs = Int(Date().timeIntervalSince(startedAt) * 1000)
            let locked = HealthKitManager.isProtectedDataInaccessible(error)
            if locked || trigger.isBackground {
                settings.pendingBackgroundSync = true
                BackgroundSyncScheduler.scheduleProcessing(earliest: 5 * 60)
                BackgroundSyncScheduler.scheduleRefresh()
            }
            let cancelled = trigger.isBackground ? "Background sync cancelled and rescheduled" : "Sync cancelled"
            let logMessage = locked ? "Deferred (iPhone locked)" : (error is CancellationError ? cancelled : error.localizedDescription)
            recordLog(trigger: trigger, succeeded: false, changes: count, durationMs: durationMs, message: logMessage)
            if trigger.isBackground && (locked || error is CancellationError) {
                if settings.lastSyncDate == nil {
                    settings.lastSyncStatus = "Waiting for iPhone unlock to finish background sync."
                }
            } else {
                settings.lastSyncStatus = error.localizedDescription
            }
            throw error
        }
    }

    func deliverPending(_ store: SyncStore) async throws {
        guard let pending = store.pending else { return }
        do {
            // A batch that is no longer approved stays queued, unsent, until it is approved again or replaced.
            try await upload(body: pending.body, to: pending.endpoint, metrics: pending.metrics, id: pending.id)
            try store.acknowledge()
        } catch let error as SyncError {
            if case .server(let code) = error, [400, 409, 413].contains(code) {
                try? store.discardPending()
            }
            throw error
        }
    }

    // The local action has no path to the delivery queue, credentials or Slack.
    func refreshLocally() async throws {
        guard !isSyncing else { return }
        isSyncing = true
        syncProgress = "Calculating on this iPhone…"
        defer { isSyncing = false; syncProgress = "" }
        _ = try await calculateReport()
    }

    private func calculateReport() async throws -> WellnessReport {
        let selected = settings.enabledMetrics
        guard !selected.isEmpty else { throw SyncError.noMetrics }
        let readings = try await HealthKitManager.shared.estimateReadings()
        let sleepGoal = settings.sleepGoal
        let result = await Task.detached(priority: .utility) {
            DailyHistory.report(readings: readings, now: .now, goal: sleepGoal)
        }.value
        try Task.checkCancellation()
        guard selected == settings.enabledMetrics else { throw CancellationError() }
        report = result
        writeProtected(result, to: estimatesFile)
        if self === Self.shared { SummarySharing.shared.publish(result) }
        return result
    }

    static func needsLocalRefresh(asOf: Date?, now: Date, calendar: Calendar = .current) -> Bool {
        guard let asOf else { return true }
        return !calendar.isDate(asOf, inSameDayAs: now) || now < asOf || now.timeIntervalSince(asOf) >= 900
    }

    func refreshIfNeeded(afterAccessReview: Bool = false) async {
        guard settings.autoRefresh, !settings.canSync, !settings.enabledMetrics.isEmpty,
              !HealthKitManager.shared.isRequestingAuthorization, !isSyncing, activeSync == nil,
              afterAccessReview || Self.needsLocalRefresh(asOf: report?.history?.asOf, now: .now) else { return }
        try? await refreshLocally()
    }

    func eraseCachedReport() throws {
        guard !isSyncing, activeSync == nil else { throw CancellationError() }
        do { try FileManager.default.removeItem(at: estimatesFile) }
        catch CocoaError.fileNoSuchFile { }
        report = nil
        if self === Self.shared { SummarySharing.shared.publish(nil) }
    }

    func clearReport() {
        report = nil
        if self === Self.shared { SummarySharing.shared.publish(nil) }
        try? FileManager.default.removeItem(at: estimatesFile)
    }

    /// Deletes queued uploads and delivery progress, e.g. after disconnecting a webhook.
    /// A later connection starts again from the full history.
    func discardOutbox() throws {
        guard !isSyncing, activeSync == nil else { throw CancellationError() }
        do { try FileManager.default.removeItem(at: storeFile) }
        catch CocoaError.fileNoSuchFile { }
    }

    private func persistDiagnostics() {
        writeProtected(syncHistory, to: diagnosticsFile)
    }

    private func writeProtected<T: Encodable>(_ value: T, to file: URL) {
        let directory = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var resource = URLResourceValues()
        resource.isExcludedFromBackup = true
        var excludedDirectory = directory
        try? excludedDirectory.setResourceValues(resource)
        if let data = try? JSONEncoder().encode(value) {
            try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    private func upload(body: Data, to endpoint: URL, metrics: Set<String>, id: UUID) async throws {
        // Checked in the same main-actor turn that starts the request, so a pause, disconnect or
        // address change made before this point can't be raced. The token comes from the item bound to `endpoint`.
        let token = try settings.authorizeUpload(to: endpoint, metrics: metrics)
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(id.uuidString, forHTTPHeaderField: "Idempotency-Key")
        if let token {
            request.setValue(token, forHTTPHeaderField: "X-Pulsewire-Token")
        }
        // Redirects must not forward health data or credentials to another endpoint.
        let (_, response) = try await session.data(for: request, delegate: NoRedirects())
        guard let http = response as? HTTPURLResponse else { throw SyncError.invalidResponse }
        guard (200...299).contains(http.statusCode) else { throw SyncError.server(http.statusCode) }
    }

    func sendTestPayload() async throws {
        guard let endpoint = settings.endpoint else {
            throw settings.needsWebhookConsent ? SyncError.webhookPaused : SyncError.notConfigured
        }
        let now = ISO8601DateFormatter().string(from: Date())
        let payload = SyncPayload(deviceTimezone: TimeZone.current.identifier, syncTimestamp: now,
            samples: [.init(type: "Steps", timestamp: now, endTimestamp: nil, value: 1234, unit: "count", metadata: ["test": "true"])])
        try await upload(body: JSONEncoder().encode(payload), to: endpoint, metrics: [], id: UUID())
    }
}

final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum SyncError: LocalizedError {
    case notConfigured, webhookPaused, noMetrics, unavailable, invalidResponse
    case server(Int)

    var errorDescription: String? {
        switch self {
        case .notConfigured: "Connect Slack or approve a custom webhook in Settings."
        case .webhookPaused: "Webhook sharing is paused. Review the connection in Settings to resume."
        case .noMetrics: "Enable at least one metric to sync."
        case .unavailable: "Health data is unavailable. Unlock your iPhone and try again."
        case .invalidResponse: "The webhook returned an invalid response."
        case .server(let code): "Webhook returned HTTP \(code). Check Settings and try again."
        }
    }
}
