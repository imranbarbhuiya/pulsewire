import Foundation
import HealthKit

struct SyncPayload: Codable {
    let version: Int = 1
    let deviceTimezone: String
    let syncTimestamp: String
    let dailySummaries: [DailySummary]?
    let samples: [HealthSample]
    
    struct DailySummary: Codable {
        let date: String
        let metrics: [String: MetricSummary]
    }
    
    struct MetricSummary: Codable {
        let type: String
        let min: Double?
        let max: Double?
        let avg: Double?
        let sum: Double?
        let count: Int
    }
    
    struct HealthSample: Codable {
        let type: String
        let timestamp: String
        let endTimestamp: String?
        let value: Double?
        let unit: String?
        let metadata: [String: String]?
    }
    
    static func build(from samples: [String: [HKSample]], timezone: TimeZone = .current) -> SyncPayload {
        let iso8601Formatter = ISO8601DateFormatter()
        iso8601Formatter.timeZone = timezone
        
        var allSamples: [HealthSample] = []
        var dailyData: [String: [String: [Double]]] = [:]
        
        for (metricType, sampleArray) in samples {
            for sample in sampleArray {
                let timestamp = iso8601Formatter.string(from: sample.startDate)
                let endTimestamp = sample.endDate != sample.startDate ? iso8601Formatter.string(from: sample.endDate) : nil
                
                var value: Double?
                var unit: String?
                var metadata: [String: String]?
                
                if let quantitySample = sample as? HKQuantitySample {
                    let preferredUnit = preferredUnit(for: quantitySample.quantityType)
                    value = quantitySample.quantity.doubleValue(for: preferredUnit)
                    unit = preferredUnit.unitString
                } else if let categorySample = sample as? HKCategorySample {
                    value = Double(categorySample.value)
                    
                    if categorySample.categoryType == HKCategoryType(.sleepAnalysis) {
                        metadata = ["stage": sleepStageString(categorySample.value)]
                    }
                } else if let workout = sample as? HKWorkout {
                    value = workout.duration / 60.0
                    unit = "minutes"
                    metadata = [
                        "activityType": workoutActivityString(workout.workoutActivityType),
                        "totalEnergyBurned": String(format: "%.0f", workout.totalEnergyBurned?.doubleValue(for: .kilocalorie()) ?? 0),
                        "totalDistance": String(format: "%.2f", workout.totalDistance?.doubleValue(for: .meter()) ?? 0)
                    ]
                }
                
                let healthSample = HealthSample(
                    type: metricType,
                    timestamp: timestamp,
                    endTimestamp: endTimestamp,
                    value: value,
                    unit: unit,
                    metadata: metadata
                )
                allSamples.append(healthSample)
                
                if let val = value {
                    let dateKey = dateString(from: sample.startDate, timezone: timezone)
                    if dailyData[dateKey] == nil {
                        dailyData[dateKey] = [:]
                    }
                    if dailyData[dateKey]![metricType] == nil {
                        dailyData[dateKey]![metricType] = []
                    }
                    dailyData[dateKey]![metricType]!.append(val)
                }
            }
        }
        
        let summaries = dailyData.map { dateKey, metrics in
            let metricSummaries = metrics.mapValues { values -> MetricSummary in
                MetricSummary(
                    type: "",
                    min: values.min(),
                    max: values.max(),
                    avg: values.reduce(0, +) / Double(values.count),
                    sum: values.reduce(0, +),
                    count: values.count
                )
            }
            return DailySummary(date: dateKey, metrics: metricSummaries)
        }.sorted { $0.date < $1.date }
        
        return SyncPayload(
            deviceTimezone: timezone.identifier,
            syncTimestamp: iso8601Formatter.string(from: Date()),
            dailySummaries: summaries.isEmpty ? nil : summaries,
            samples: allSamples.sorted { $0.timestamp < $1.timestamp }
        )
    }
    
    private static func preferredUnit(for quantityType: HKQuantityType) -> HKUnit {
        switch quantityType {
        case HKQuantityType(.heartRate), HKQuantityType(.restingHeartRate), HKQuantityType(.walkingHeartRateAverage):
            return HKUnit.count().unitDivided(by: .minute())
        case HKQuantityType(.heartRateVariabilitySDNN):
            return .secondUnit(with: .milli)
        case HKQuantityType(.oxygenSaturation):
            return .percent()
        case HKQuantityType(.appleSleepingWristTemperature):
            return .degreeCelsius()
        case HKQuantityType(.respiratoryRate):
            return HKUnit.count().unitDivided(by: .minute())
        case HKQuantityType(.stepCount):
            return .count()
        case HKQuantityType(.activeEnergyBurned):
            return .kilocalorie()
        case HKQuantityType(.appleExerciseTime):
            return .minute()
        default:
            return .count()
        }
    }
    
    private static func sleepStageString(_ value: Int) -> String {
        guard let stage = HKCategoryValueSleepAnalysis(rawValue: value) else { return "unknown" }
        switch stage {
        case .inBed: return "inBed"
        case .asleepUnspecified: return "asleep"
        case .awake: return "awake"
        case .asleepCore: return "core"
        case .asleepDeep: return "deep"
        case .asleepREM: return "rem"
        @unknown default: return "unknown"
        }
    }
    
    private static func workoutActivityString(_ type: HKWorkoutActivityType) -> String {
        switch type {
        case .running: return "running"
        case .cycling: return "cycling"
        case .walking: return "walking"
        case .swimming: return "swimming"
        case .yoga: return "yoga"
        case .functionalStrengthTraining: return "strength"
        case .traditionalStrengthTraining: return "strength"
        case .hiking: return "hiking"
        default: return "other"
        }
    }
    
    private static func dateString(from date: Date, timezone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = timezone
        return formatter.string(from: date)
    }
}
