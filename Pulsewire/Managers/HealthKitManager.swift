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
        guard isAvailable, AppSettings.shared.canSync else { return }
        for metric in enabledMetrics where observers[metric] == nil {
            let query = HKObserverQuery(sampleType: metric.sampleType, predicate: nil) { _, completion, error in
                // HealthKit permits completion on any queue, but its callback lacks Sendable.
                nonisolated(unsafe) let finish = completion
                Task { @MainActor in
                    defer { finish() }
                    guard error == nil else { return }
                    await SyncManager.shared.handleObserverDelivery()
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
        let enabled = AppSettings.shared.canSync ? Set(enabledMetrics) : []
        for metric in HealthMetric.allCases {
            let type = metric.sampleType
            do {
                if enabled.contains(metric) {
                    try await store.enableBackgroundDelivery(for: type, frequency: .immediate)
                } else {
                    if let query = observers.removeValue(forKey: metric) {
                        store.stop(query)
                    }
                    try await store.disableBackgroundDelivery(for: type)
                }
            } catch {
                authorizationError = "Background delivery: \(error.localizedDescription)"
            }
        }
        BackgroundSyncScheduler.scheduleRefresh()
    }

    func estimateReadings(now: Date = .now) async throws -> [WellnessCalculator.Reading] {
        guard isAvailable else { throw SyncError.unavailable }
        let predicate = HKQuery.predicateForSamples(withStart: now.addingTimeInterval(-Double(WellnessCalculator.lookbackDays) * 86_400), end: now, options: .strictStartDate)
        let recentActivityCutoff = now.addingTimeInterval(-48 * 3600)
        // Historical steps and exercise retain their timing for the inactive HRV baseline.
        let metricsToQuery = enabledMetrics
        var allReadings: [WellnessCalculator.Reading] = []
        for metric in metricsToQuery {
            try Task.checkCancellation()
            let aggregateOld = metric == .activeEnergy
            let metricReadings = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[WellnessCalculator.Reading], Error>) in
                let query = HKSampleQuery(sampleType: metric.sampleType, predicate: predicate, limit: HKObjectQueryNoLimit,
                    sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]) { _, result, error in
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }
                    let converted: [WellnessCalculator.Reading] = autoreleasepool {
                        Self.convertToReadings(result ?? [], metric: metric, aggregateBefore: aggregateOld ? recentActivityCutoff : nil)
                    }
                    continuation.resume(returning: converted)
                }
                store.execute(query)
            }
            allReadings.append(contentsOf: metricReadings)
        }
        return allReadings
    }

    private nonisolated static func convertToReadings(_ samples: [HKSample], metric: HealthMetric,
                                                      aggregateBefore cutoff: Date?) -> [WellnessCalculator.Reading] {
        struct DayBucket: Hashable {
            let source: String
            let day: Date
        }
        let calendar = Calendar.current
        var dailyTotals: [DayBucket: Double] = [:]
        var readings: [WellnessCalculator.Reading] = []
        readings.reserveCapacity(cutoff == nil ? samples.count : min(samples.count, 512))
        for sample in samples {
            let value: Double
            var motion: String?
            if let quantitySample = sample as? HKQuantitySample {
                let unit = SyncPayload.preferredUnit(for: quantitySample.quantityType)
                value = quantitySample.quantity.doubleValue(for: unit)
                if let context = sample.metadata?[HKMetadataKeyHeartRateMotionContext] as? NSNumber {
                    motion = context.intValue == 1 ? "sedentary" : context.intValue == 2 ? "active" : "unknown"
                }
            } else if let categorySample = sample as? HKCategorySample {
                value = metric == .mindfulMinutes ? sample.endDate.timeIntervalSince(sample.startDate) / 60 : Double(categorySample.value)
            } else if let workout = sample as? HKWorkout {
                value = workout.duration / 60.0
            } else {
                continue
            }
            guard value.isFinite, value >= 0 else { continue }
            let source = sample.sourceRevision.source.bundleIdentifier
            if let cutoff, sample.endDate < cutoff {
                let day = calendar.startOfDay(for: sample.startDate)
                dailyTotals[DayBucket(source: source, day: day), default: 0] += value
            } else {
                readings.append(.init(metric: metric, date: sample.startDate, end: sample.endDate,
                    value: value, source: source, motion: motion, activityType: (sample as? HKWorkout)?.workoutActivityType.rawValue))
            }
        }
        for (bucket, total) in dailyTotals {
            readings.append(.init(metric: metric, date: bucket.day, end: bucket.day,
                value: total, source: bucket.source, motion: nil))
        }
        return readings
    }

    static func isAuthorizationUndetermined(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == HKErrorDomain && nsError.code == HKError.Code.errorAuthorizationNotDetermined.rawValue
    }

    static func isProtectedDataInaccessible(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == HKErrorDomain && nsError.code == HKError.Code.errorDatabaseInaccessible.rawValue
    }

    struct Batch {
        let samples: [HKSample]
        let deleted: [HKDeletedObject]
        let anchor: HKQueryAnchor
    }

    nonisolated static func initialBackfillDays(for metric: HealthMetric) -> Int {
        switch metric {
        case .activeEnergy, .steps, .heartRate, .exerciseMinutes: 30
        default: 90
        }
    }

    static func initialBackfillStart(for metric: HealthMetric, now: Date = .now) -> Date {
        now.addingTimeInterval(-Double(initialBackfillDays(for: metric)) * 86_400)
    }

    func fetch(_ metric: HealthMetric, anchor: HKQueryAnchor?, since startDate: Date? = nil) async throws -> Batch {
        let type = metric.sampleType
        let predicate = startDate.map { HKQuery.predicateForSamples(withStart: $0, end: nil, options: .strictStartDate) }
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKAnchoredObjectQuery(type: type, predicate: predicate, anchor: anchor, limit: 500) {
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
