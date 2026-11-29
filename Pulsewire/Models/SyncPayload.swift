import Foundation
import HealthKit

struct SyncPayload: Codable, Sendable {
    var version: Int = 1
    let deviceTimezone: String
    let syncTimestamp: String
    let samples: [HealthSample]
    var enabledMetrics: [String]? = nil
    var estimates: WellnessEstimates? = nil

    struct HealthSample: Codable, Sendable {
        var id: UUID? = nil
        let type: String
        let timestamp: String
        let endTimestamp: String?
        let value: Double?
        let unit: String?
        let metadata: [String: String]?
    }

    var deletedSamples: [DeletedSample] = []

    struct DeletedSample: Codable, Sendable {
        let id: UUID
        let type: String
    }

    static func build(from samples: [String: [HKSample]], timezone: TimeZone = .current) -> SyncPayload {
        let iso8601Formatter = ISO8601DateFormatter()
        iso8601Formatter.timeZone = timezone

        var allSamples: [HealthSample] = []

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
                    if let motion = sample.metadata?[HKMetadataKeyHeartRateMotionContext] as? NSNumber {
                        metadata = ["motionContext": motion.intValue == 1 ? "sedentary" : motion.intValue == 2 ? "active" : "unknown"]
                    }
                } else if let categorySample = sample as? HKCategorySample {
                    value = Double(categorySample.value)

                    if categorySample.categoryType == HKCategoryType(.sleepAnalysis) {
                        metadata = ["stage": sleepStageString(categorySample.value)]
                    } else if categorySample.categoryType == HKCategoryType(.mindfulSession) {
                        value = sample.endDate.timeIntervalSince(sample.startDate) / 60
                        unit = "minutes"
                    }
                } else if let workout = sample as? HKWorkout {
                    value = workout.duration / 60.0
                    unit = "minutes"
                    metadata = [
                        "activityType": String(workout.workoutActivityType.rawValue),
                        "totalEnergyBurned": String(format: "%.0f", workout.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()?.doubleValue(for: .kilocalorie()) ?? 0),
                        "totalDistance": String(format: "%.2f", workout.totalDistance?.doubleValue(for: .meter()) ?? 0)
                    ]
                }

                metadata = (metadata ?? [:]).merging([
                    "sourceBundleIdentifier": sample.sourceRevision.source.bundleIdentifier
                ]) { _, source in source }

                let healthSample = HealthSample(
                    id: sample.uuid,
                    type: metricType,
                    timestamp: timestamp,
                    endTimestamp: endTimestamp,
                    value: value,
                    unit: unit,
                    metadata: metadata
                )
                allSamples.append(healthSample)

            }
        }

        return SyncPayload(
            deviceTimezone: timezone.identifier,
            syncTimestamp: iso8601Formatter.string(from: Date()),
            samples: allSamples.sorted { $0.timestamp < $1.timestamp }
        )
    }

    static func preferredUnit(for quantityType: HKQuantityType) -> HKUnit {
        switch quantityType {
        case HKQuantityType(.heartRate), HKQuantityType(.restingHeartRate), HKQuantityType(.walkingHeartRateAverage), HKQuantityType(.heartRateRecoveryOneMinute):
            return HKUnit.count().unitDivided(by: .minute())
        case HKQuantityType(.heartRateVariabilitySDNN), HKQuantityType(.heartRateVariabilityRMSSD):
            return .secondUnit(with: .milli)
        case HKQuantityType(.oxygenSaturation):
            return .percent()
        case HKQuantityType(.appleSleepingWristTemperature):
            return .degreeCelsius()
        case HKQuantityType(.respiratoryRate):
            return HKUnit.count().unitDivided(by: .minute())
        case HKQuantityType(.stepCount), HKQuantityType(.appleSleepingBreathingDisturbances):
            return .count()
        case HKQuantityType(.activeEnergyBurned):
            return .kilocalorie()
        case HKQuantityType(.appleExerciseTime), HKQuantityType(.timeInDaylight):
            return .minute()
        case HKQuantityType(.vo2Max):
            return HKUnit.literUnit(with: .milli).unitDivided(by: HKUnit.gramUnit(with: .kilo).unitMultiplied(by: .minute()))
        case HKQuantityType(.workoutEffortScore), HKQuantityType(.estimatedWorkoutEffortScore):
            return .appleEffortScore()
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

}
