import Testing
import HealthKit
@testable import Pulsewire

struct SyncPayloadTests {
    private let date = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func quantitiesUseCorrectUnitsAndStableIDs() throws {
        let cases: [(HealthMetric, HKQuantityTypeIdentifier, HKUnit, Double)] = [
            (.heartRate, .heartRate, .count().unitDivided(by: .minute()), 72),
            (.restingHeartRate, .restingHeartRate, .count().unitDivided(by: .minute()), 60),
            (.walkingHeartRate, .walkingHeartRateAverage, .count().unitDivided(by: .minute()), 90),
            (.heartRateVariability, .heartRateVariabilitySDNN, .secondUnit(with: .milli), 35),
            (.heartRateVariabilityRMSSD, .heartRateVariabilityRMSSD, .secondUnit(with: .milli), 45),
            (.bloodOxygen, .oxygenSaturation, .percent(), 0.98),
            (.sleepingWristTemperature, .appleSleepingWristTemperature, .degreeCelsius(), 36.5),
            (.respiratoryRate, .respiratoryRate, .count().unitDivided(by: .minute()), 16),
            (.steps, .stepCount, .count(), 100),
            (.activeEnergy, .activeEnergyBurned, .kilocalorie(), 80),
            (.exerciseMinutes, .appleExerciseTime, .minute(), 30),
            (.heartRateRecovery, .heartRateRecoveryOneMinute, .count().unitDivided(by: .minute()), 32),
            (.vo2Max, .vo2Max, HKUnit.literUnit(with: .milli).unitDivided(by: HKUnit.gramUnit(with: .kilo).unitMultiplied(by: .minute())), 46.5),
            (.workoutEffort, .workoutEffortScore, .appleEffortScore(), 7),
            (.estimatedWorkoutEffort, .estimatedWorkoutEffortScore, .appleEffortScore(), 6),
            (.breathingDisturbances, .appleSleepingBreathingDisturbances, .count(), 4),
            (.timeInDaylight, .timeInDaylight, .minute(), 45)
        ]
        for (metric, type, unit, value) in cases {
            let sample = HKQuantitySample(type: HKQuantityType(type), quantity: HKQuantity(unit: unit, doubleValue: value), start: date, end: date)
            let payload = SyncPayload.build(from: [metric.rawValue: [sample]])
            let result = try #require(payload.samples.first)
            #expect(result.id == sample.uuid)
            #expect(result.type == metric.rawValue)
            #expect(result.unit == unit.unitString)
            #expect(abs((result.value ?? 0) - value) < 0.0001)
            #expect(result.endTimestamp == nil)
            #expect(result.metadata?["sourceBundleIdentifier"] == sample.sourceRevision.source.bundleIdentifier)
        }
    }

    @Test func sleepAndMindfulness() throws {
        let sleep = HKCategorySample(type: HKCategoryType(.sleepAnalysis), value: HKCategoryValueSleepAnalysis.asleepDeep.rawValue, start: date, end: date.addingTimeInterval(3600))
        let mindful = HKCategorySample(type: HKCategoryType(.mindfulSession), value: HKCategoryValue.notApplicable.rawValue, start: date, end: date.addingTimeInterval(60))
        let payload = SyncPayload.build(from: [HealthMetric.sleepAnalysis.rawValue: [sleep], HealthMetric.mindfulMinutes.rawValue: [mindful]])
        let result = try #require(payload.samples.first { $0.type == HealthMetric.sleepAnalysis.rawValue })
        #expect(result.metadata?["stage"] == "deep")
        #expect(result.endTimestamp != nil)
        #expect(payload.samples.count == 2)
    }

    @Test func orderingTimezoneAndJSONRoundTrip() throws {
        let type = HKQuantityType(.stepCount)
        let early = HKQuantitySample(type: type, quantity: HKQuantity(unit: .count(), doubleValue: 10), start: date, end: date)
        let late = HKQuantitySample(type: type, quantity: HKQuantity(unit: .count(), doubleValue: 20), start: date.addingTimeInterval(60), end: date.addingTimeInterval(60))
        let zone = try #require(TimeZone(identifier: "Asia/Kolkata"))
        var payload = SyncPayload.build(from: ["Steps": [late, early]], timezone: zone)
        let deletedID = UUID()
        payload.deletedSamples = [.init(id: deletedID, type: "Steps")]
        payload.enabledMetrics = ["Steps"]
        let data = try JSONEncoder().encode(payload)
        let decoded = try JSONDecoder().decode(SyncPayload.self, from: data)
        #expect(decoded.version == 1)
        #expect(decoded.samples.map(\.id) == [early.uuid, late.uuid])
        #expect(decoded.deviceTimezone == zone.identifier)
        #expect(decoded.samples[0].timestamp.hasSuffix("+05:30"))
        #expect(decoded.deletedSamples[0].id == deletedID)
        #expect(decoded.deletedSamples[0].type == "Steps")
        #expect(decoded.enabledMetrics == ["Steps"])
    }

    @Test func emptyPayload() {
        let payload = SyncPayload.build(from: [:])
        #expect(payload.samples.isEmpty)
        #expect(payload.deletedSamples.isEmpty)
    }

    @Test func heartbeatContainsSelectionWithoutSamples() throws {
        let payload = SyncPayload(deviceTimezone: "UTC", syncTimestamp: "2026-01-01T12:00:00Z",
            samples: [], enabledMetrics: ["Steps", "Heart Rate"])
        let decoded = try JSONDecoder().decode(SyncPayload.self, from: JSONEncoder().encode(payload))
        #expect(decoded.samples.isEmpty)
        #expect(decoded.deletedSamples.isEmpty)
        #expect(decoded.enabledMetrics == ["Steps", "Heart Rate"])
    }
}
