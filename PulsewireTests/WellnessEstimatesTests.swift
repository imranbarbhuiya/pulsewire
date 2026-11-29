import Testing
import Foundation
@testable import Pulsewire

struct WellnessEstimatesTests {
    let now = Date(timeIntervalSince1970: 1_700_006_400)
    var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = .gmt
        return result
    }

    func sample(_ metric: HealthMetric, _ value: Double, date: Date? = nil, duration: Double = 0,
                source: String = "synthetic.watch", motion: String? = nil) -> SyncPayload.HealthSample {
        let date = date ?? now.addingTimeInterval(-600)
        var metadata = ["sourceBundleIdentifier": source]
        if let motion { metadata["motionContext"] = motion }
        return .init(id: UUID(), type: metric.rawValue, timestamp: date.ISO8601Format(),
            endTimestamp: date.addingTimeInterval(duration).ISO8601Format(), value: value, unit: nil, metadata: metadata)
    }

    func history(sleepHours: Double = 8, hrv: Double = 45, heartRate: Double = 65, load: Double = 0) -> [SyncPayload.HealthSample] {
        var samples: [SyncPayload.HealthSample] = []
        for day in 0...14 {
            let date = now.addingTimeInterval(-Double(day) * 86_400 - 600)
            samples += [sample(.heartRateVariabilityRMSSD, day == 0 ? hrv : 45, date: date),
                        sample(.heartRate, day == 0 ? heartRate : 65, date: date, motion: "sedentary"),
                        sample(.restingHeartRate, 60, date: date.addingTimeInterval(-6 * 3600)),
                        sample(.sleepAnalysis, 3, date: date.addingTimeInterval(-Double(day == 0 ? sleepHours : 8) * 3600 - 4 * 3600), duration: Double(day == 0 ? sleepHours : 8) * 3600),
                        sample(.activeEnergy, day == 0 ? load : 400, date: date.addingTimeInterval(-3 * 3600), duration: 2 * 3600)]
        }
        return samples
    }

    func calculate(_ samples: [SyncPayload.HealthSample], at date: Date? = nil) -> WellnessEstimates {
        WellnessCalculator.calculate(samples, now: date ?? now, calendar: calendar)
    }

    @Test func independentScoresRespondToHRVSleepAndLoad() throws {
        let rested = calculate(history())
        let stressed = calculate(history(hrv: 20, heartRate: 85))
        let tired = calculate(history(sleepHours: 4))
        let exercised = calculate(history(load: 800))
        #expect(rested.stress?.value == 30)
        #expect(try #require(stressed.stress?.value) > #require(rested.stress?.value))
        #expect(try #require(tired.energy?.value) < #require(rested.energy?.value))
        #expect(tired.stress == rested.stress)
        #expect(try #require(exercised.energy?.value) < #require(rested.energy?.value))
        #expect(rested.energy?.value != 100 - (rested.stress?.value ?? 0))
    }

    @Test func workoutsAndMovementWithholdStressWithoutAssumingRecovery() throws {
        let base = history()
        for activity in [sample(.workouts, 30, date: now.addingTimeInterval(-3600), duration: 30 * 60),
                         sample(.steps, 300, date: now.addingTimeInterval(-900), duration: 899)] {
            let result = calculate(base + [activity])
            #expect(result.state == "active")
            #expect(result.stress == nil)
            #expect(result.energy != nil)
            #expect(result.slackText.contains("Stress Active"))
        }
    }

    @Test func missingStaleFutureInvalidAndInsufficientDaysStayUnavailable() {
        #expect(calculate([]).stress == nil)
        #expect(calculate([]).energy == nil)
        let oneDay = Array(repeating: sample(.heartRateVariabilityRMSSD, 40, date: now.addingTimeInterval(-86_400)), count: 50)
        #expect(calculate(oneDay + [sample(.heartRateVariabilityRMSSD, 20)]).stress == nil)
        let old = history().filter { $0.timestamp < now.addingTimeInterval(-90 * 60).ISO8601Format() }
        #expect(calculate(old).stress == nil)
        #expect(calculate(old).energy == nil)
        let bad = [sample(.heartRateVariabilityRMSSD, .nan), sample(.heartRateVariabilityRMSSD, -2),
                   sample(.heartRateVariabilityRMSSD, 40, date: now.addingTimeInterval(1))]
        #expect(calculate(bad).stress == nil)
    }

    @Test func metricsAndSourcesDoNotShareHRVBaselines() throws {
        let reference = history().filter { $0.type != HealthMetric.heartRateVariabilityRMSSD.rawValue || $0.timestamp < now.addingTimeInterval(-86_000).ISO8601Format() }
        #expect(calculate(reference + [sample(.heartRateVariabilityRMSSD, 20, source: "synthetic.other")]).stress == nil)
        let sdnn = history().map { sample -> SyncPayload.HealthSample in
            .init(id: sample.id, type: sample.type == HealthMetric.heartRateVariabilityRMSSD.rawValue ? HealthMetric.heartRateVariability.rawValue : sample.type,
                  timestamp: sample.timestamp, endTimestamp: sample.endTimestamp, value: sample.value, unit: sample.unit, metadata: sample.metadata)
        }
        #expect(calculate(sdnn + [sample(.heartRateVariabilityRMSSD, 10)]).stress?.value == 30)
    }

    @Test func overlappingSleepAndAlternateSourcesDoNotDoubleCount() {
        let base = history()
        let duplicateSleep = base.filter { $0.type == HealthMetric.sleepAnalysis.rawValue }
        let secondSource = base.map { item in sample(HealthMetric(rawValue: item.type) ?? .steps, item.value ?? 0,
            date: (try? Date(item.timestamp, strategy: .iso8601)), source: "synthetic.other") }
        #expect(calculate(base + duplicateSleep).energy == calculate(base).energy)
        #expect(calculate(base + secondSource).energy == calculate(base).energy)
    }

    @Test func elapsedTimeDoesNotRenewMeasurementFreshnessAndPayloadRoundTrips() throws {
        let original = calculate(history())
        let later = calculate(history(), at: now.addingTimeInterval(30 * 60))
        #expect(original.stress?.validUntil == later.stress?.validUntil)
        #expect(original.energy?.validUntil == later.energy?.validUntil)
        #expect(try #require(later.energy?.value) < #require(original.energy?.value))
        let body = SyncPayload(deviceTimezone: "UTC", syncTimestamp: now.ISO8601Format(), samples: [], estimates: original)
        let encoded = try JSONEncoder().encode(body)
        #expect(try JSONDecoder().decode(SyncPayload.self, from: encoded).estimates == original)
        #expect(original.slackText.contains("Stress ~30 · Energy ~"))
        #expect(original.stress?.isFresh(at: now.addingTimeInterval(90 * 60)) == false)
    }

    @Test func energyGoalAndContextDoNotInventMedicalScores() throws {
        let samples = history()
        let highGoal = WellnessCalculator.calculate(samples, now: now, calendar: calendar, sleepGoal: 10)
        #expect(try #require(highGoal.energy?.value) < #require(calculate(samples).energy?.value))
        let mindful = samples + [sample(.mindfulMinutes, 60, date: now.addingTimeInterval(-3600), duration: 30 * 60)]
        #expect(calculate(mindful).energy == calculate(samples).energy)
        #expect(calculate(samples).context.contains { $0.contains("Sparse") })
    }
    @Test func timeOfDayAndPriorDaysAreRequiredForStress() {
        let shifted = history().map { item -> SyncPayload.HealthSample in
            guard item.type == HealthMetric.heartRateVariabilityRMSSD.rawValue,
                  let date = try? Date(item.timestamp, strategy: .iso8601), now.timeIntervalSince(date) > 86_000 else { return item }
            return sample(.heartRateVariabilityRMSSD, item.value ?? 0, date: date.addingTimeInterval(-5 * 3600))
        }
        #expect(calculate(shifted).stress == nil)
    }

    @Test func nappingRechargesButOverlappingActivityIsNotChargedTwice() throws {
        let base = history(load: 400)
        let nap = sample(.sleepAnalysis, 1, date: now.addingTimeInterval(-2 * 3600), duration: 3600)
        #expect(try #require(calculate(base + [nap]).energy?.value) > #require(calculate(base).energy?.value))
        let steps = sample(.steps, 10_000, date: now.addingTimeInterval(-3 * 3600), duration: 3600)
        #expect(calculate(base + [steps]).energy == calculate(base).energy)
    }

    @Test func unusualVitalsReduceConfidenceWithoutChangingScores() throws {
        var samples = history()
        for day in 1...14 {
            samples.append(sample(.sleepingWristTemperature, 35, date: now.addingTimeInterval(-Double(day) * 86_400)))
        }
        let result = calculate(samples + [sample(.sleepingWristTemperature, 37)])
        #expect(result.stress?.value == calculate(samples).stress?.value)
        #expect(result.stress?.confidence == "low")
        #expect(result.energy?.confidence == "low")
        #expect(result.context.contains { $0.contains("Sleeping Wrist Temperature") })
    }

    @Test func largeHistoryStaysDeterministicAndBounded() throws {
        let extra = (1...40_000).map { index in
            sample(.heartRate, 65, date: now.addingTimeInterval(-Double(index) * 60), motion: "sedentary")
        }
        let first = calculate(history() + extra)
        #expect(first == calculate(history() + extra.reversed()))
        #expect(try #require(first.energy?.value) >= 0)
        #expect(try #require(first.stress?.value) <= 100)
    }

    private func longDay(awakeHours: Int, sleepHours: Double = 8, elevated: Bool = true) -> (samples: [SyncPayload.HealthSample], now: Date) {
        let wake = calendar.startOfDay(for: now).addingTimeInterval(6 * 3600)
        let date = wake.addingTimeInterval(Double(awakeHours) * 3600)
        var samples: [SyncPayload.HealthSample] = []
        for day in 0...14 {
            let morning = wake.addingTimeInterval(-Double(day) * 86_400)
            let hours = day == 0 ? sleepHours : 8
            samples += [sample(.sleepAnalysis, 3, date: morning.addingTimeInterval(-hours * 3600), duration: hours * 3600),
                        sample(.restingHeartRate, 60, date: morning),
                        sample(.heartRateVariabilityRMSSD, 45, date: morning.addingTimeInterval(-3600)),
                        sample(.activeEnergy, 400, date: morning.addingTimeInterval(2 * 3600), duration: 6 * 3600)]
            for hour in 0..<(day == 0 ? awakeHours : 16) {
                let time = morning.addingTimeInterval(Double(hour) * 3600 + 30 * 60)
                samples += [sample(.heartRateVariabilityRMSSD, day == 0 && elevated ? 33 : 45, date: time),
                            sample(.heartRate, day == 0 && elevated ? 75 : 65, date: time, motion: "sedentary")]
            }
        }
        return (samples, date)
    }

    @Test(arguments: [12, 16, 23])
    func sustainedModerateStressAndTypicalActivityDoNotPinEnergyToZero(awakeHours: Int) throws {
        let day = longDay(awakeHours: awakeHours)
        let result = calculate(day.samples, at: day.now)
        #expect(result.algorithm == "pulsewire-wellness-v2")
        #expect(try #require(result.energy?.value) > 0)
        #expect(try #require(result.energy?.value) < 100)
        #expect(result.slackText.contains("Energy ~0 ") == false)
    }

    @Test func longerDaysStressAndSleepDebtStillReduceEnergy() throws {
        let shortDay = longDay(awakeHours: 12)
        let extendedDay = longDay(awakeHours: 23)
        let calmDay = self.longDay(awakeHours: 23, elevated: false)
        let shortSleep = self.longDay(awakeHours: 23, sleepHours: 4)
        let shortEnergy = try #require(calculate(shortDay.samples, at: shortDay.now).energy?.value)
        let longEnergy = try #require(calculate(extendedDay.samples, at: extendedDay.now).energy?.value)
        let calmEnergy = try #require(calculate(calmDay.samples, at: calmDay.now).energy?.value)
        let tiredEnergy = try #require(calculate(shortSleep.samples, at: shortSleep.now).energy?.value)
        #expect(longEnergy < shortEnergy)
        #expect(longEnergy < calmEnergy)
        #expect(tiredEnergy < longEnergy)
    }

    @Test func baselineDaysNeverExceedsServerContractMaximum() {
        var samples: [SyncPayload.HealthSample] = []
        for day in 1...29 {
            let start = now.addingTimeInterval(-Double(day) * 86_400 + 60)
            samples.append(sample(.sleepAnalysis, 3, date: start, duration: 7 * 3600))
        }
        // Two main sleeps ending on the current day plus 29 prior calendar days.
        samples.append(sample(.sleepAnalysis, 3, date: now.addingTimeInterval(-16 * 3600), duration: 6 * 3600))
        samples.append(sample(.sleepAnalysis, 3, date: now.addingTimeInterval(-5 * 3600), duration: 4 * 3600))
        let result = calculate(samples)
        #expect(result.baselineDays <= 29)
    }
}
