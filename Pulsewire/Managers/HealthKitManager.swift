import Foundation
import HealthKit
import Observation

@MainActor
@Observable
final class HealthKitManager {
    static let shared = HealthKitManager()
    private let store = HKHealthStore()
    private var observers: [HealthMetric: HKObserverQuery] = [:]
    var authorizationError: String?
    var isRequestingAuthorization = false
    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    func requestAuthorization() async {
        guard isAvailable else {
            authorizationError = "Health data is unavailable on this device."
            return
        }
        isRequestingAuthorization = true
        defer { isRequestingAuthorization = false }
        do {
            let metrics = enabledMetrics
            guard !metrics.isEmpty else { return }
            try await store.requestAuthorization(toShare: [], read: Set(metrics.map(\.sampleType)))
            await updateObservers()
        } catch {
            authorizationError = error.localizedDescription
        }
    }

    var enabledMetrics: [HealthMetric] {
        HealthMetric.allCases.filter { AppSettings.shared.enabledMetrics.contains($0.rawValue) }
    }

    func startObservers() {
        guard isAvailable else { return }
        for metric in enabledMetrics where observers[metric] == nil {
            let query = HKObserverQuery(sampleType: metric.sampleType, predicate: nil) { _, completion, error in
                // HealthKit permits completion on any queue, but its callback lacks Sendable.
                nonisolated(unsafe) let finish = completion
                Task { @MainActor in
                    defer { finish() }
                    guard error == nil else { return }
                    try? await SyncManager.shared.syncNow()
                }
            }
            observers[metric] = query
            store.execute(query)
        }
    }

    func updateObservers() async {
        guard isAvailable else { return }
        startObservers()
        authorizationError = nil
        for metric in HealthMetric.allCases {
            let type = metric.sampleType
            do {
                if enabledMetrics.contains(metric) {
                    try await store.enableBackgroundDelivery(for: type, frequency: .immediate)
                } else {
                    if let query = observers.removeValue(forKey: metric) {
                        store.stop(query)
                        try await store.disableBackgroundDelivery(for: type)
                    }
                }
            } catch {
                authorizationError = "Background delivery: \(error.localizedDescription)"
            }
        }
    }

    func recentHRV(now: Date = .now) async throws -> [HRVReading] {
        guard isAvailable else { throw SyncError.unavailable }
        let predicate = HKQuery.predicateForSamples(withStart: now.addingTimeInterval(-31 * 86_400), end: now, options: .strictStartDate)
        var readings: [HRVReading] = []
        for metric in [HealthMetric.heartRateVariabilityRMSSD, .heartRateVariability] where enabledMetrics.contains(metric) {
            let type = HKQuantityType(metric == .heartRateVariabilityRMSSD ? .heartRateVariabilityRMSSD : .heartRateVariabilitySDNN)
            let query = HKSampleQueryDescriptor(predicates: [.quantitySample(type: type, predicate: predicate)],
                sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)])
            let samples = try await query.result(for: store)
            readings += samples.map {
                HRVReading(id: $0.uuid, metric: metric, date: $0.startDate,
                    milliseconds: $0.quantity.doubleValue(for: .secondUnit(with: .milli)),
                    source: $0.sourceRevision.source.bundleIdentifier)
            }
        }
        return readings
    }

    struct Batch {
        let samples: [HKSample]
        let deleted: [HKDeletedObject]
        let anchor: HKQueryAnchor
    }

    func fetch(_ metric: HealthMetric, anchor: HKQueryAnchor?) async throws -> Batch {
        let type = metric.sampleType
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKAnchoredObjectQuery(type: type, predicate: nil, anchor: anchor, limit: 500) {
                _, samples, deleted, newAnchor, error in
                if let error { continuation.resume(throwing: error) }
                else if let newAnchor {
                    continuation.resume(returning: Batch(samples: samples ?? [], deleted: deleted ?? [], anchor: newAnchor))
                } else { continuation.resume(throwing: SyncError.unavailable) }
            }
            store.execute(query)
        }
    }
}
