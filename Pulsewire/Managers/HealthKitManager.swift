import Foundation
import HealthKit
import Combine

@MainActor
class HealthKitManager: ObservableObject {
    static let shared = HealthKitManager()
    
    private let healthStore = HKHealthStore()
    @Published var isAuthorized = false
    @Published var authorizationError: String?
    
    private var observers: [HKObserverQuery] = []
    private let anchorKey = "healthkit.anchors"
    
    private init() {}
    
    var isHealthKitAvailable: Bool {
        HKHealthStore.isHealthDataAvailable()
    }
    
    func requestAuthorization(for metrics: Set<HealthMetric>) async {
        guard isHealthKitAvailable else {
            authorizationError = "HealthKit is not available on this device"
            return
        }
        
        let sampleTypes = Set(metrics.compactMap { $0.sampleType })
        
        do {
            try await healthStore.requestAuthorization(toShare: [], read: sampleTypes)
            isAuthorized = true
            authorizationError = nil
            
            for metric in metrics {
                enableBackgroundDelivery(for: metric)
                setupObserver(for: metric)
            }
        } catch {
            authorizationError = "Failed to authorize: \(error.localizedDescription)"
            isAuthorized = false
        }
    }
    
    func fetchSamples(for metric: HealthMetric, since: Date) async throws -> [HKSample] {
        guard let sampleType = metric.sampleType else { return [] }
        
        let predicate = HKQuery.predicateForSamples(withStart: since, end: Date(), options: .strictStartDate)
        
        let anchor = loadAnchor(for: metric)
        
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKAnchoredObjectQuery(
                type: sampleType,
                predicate: predicate,
                anchor: anchor,
                limit: HKObjectQueryNoLimit
            ) { [weak self] query, samples, deletedObjects, newAnchor, error in
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                
                if let newAnchor = newAnchor {
                    self?.saveAnchor(newAnchor, for: metric)
                }
                
                continuation.resume(returning: samples ?? [])
            }
            
            healthStore.execute(query)
        }
    }
    
    func fetchAllEnabledMetrics(since: Date) async throws -> [String: [HKSample]] {
        let settings = AppSettings.shared
        let enabledMetrics = HealthMetric.allCases.filter { settings.enabledMetrics.contains($0.rawValue) }
        
        var results: [String: [HKSample]] = [:]
        
        for metric in enabledMetrics {
            let samples = try await fetchSamples(for: metric, since: since)
            if !samples.isEmpty {
                results[metric.rawValue] = samples
            }
        }
        
        return results
    }
    
    private func enableBackgroundDelivery(for metric: HealthMetric) {
        guard let sampleType = metric.sampleType else { return }
        
        healthStore.enableBackgroundDelivery(for: sampleType, frequency: .immediate) { success, error in
            if let error = error {
                print("Failed to enable background delivery for \(metric.rawValue): \(error.localizedDescription)")
            }
        }
    }
    
    private func setupObserver(for metric: HealthMetric) {
        guard let sampleType = metric.sampleType else { return }
        
        let query = HKObserverQuery(sampleType: sampleType, predicate: nil) { [weak self] query, completionHandler, error in
            if let error = error {
                print("Observer query error for \(metric.rawValue): \(error.localizedDescription)")
                completionHandler()
                return
            }
            
            Task { @MainActor in
                await SyncManager.shared.triggerSync()
            }
            
            completionHandler()
        }
        
        healthStore.execute(query)
        observers.append(query)
    }
    
    func disableBackgroundDelivery(for metric: HealthMetric) {
        guard let sampleType = metric.sampleType else { return }
        healthStore.disableBackgroundDelivery(for: sampleType) { _, _ in }
    }
    
    private func loadAnchor(for metric: HealthMetric) -> HKQueryAnchor? {
        guard let data = UserDefaults.standard.data(forKey: anchorKey(for: metric)) else {
            return nil
        }
        
        return try? NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: data)
    }
    
    private func saveAnchor(_ anchor: HKQueryAnchor, for metric: HealthMetric) {
        if let data = try? NSKeyedArchiver.archivedData(withRootObject: anchor, requiringSecureCoding: true) {
            UserDefaults.standard.set(data, forKey: anchorKey(for: metric))
        }
    }
    
    private func anchorKey(for metric: HealthMetric) -> String {
        "\(anchorKey).\(metric.rawValue)"
    }
}
