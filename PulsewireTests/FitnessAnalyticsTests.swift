import Testing
import Foundation
@testable import Pulsewire

struct FitnessAnalyticsTests {
    typealias Reading = WellnessCalculator.Reading

    /// 2026-06-15 18:00 UTC.
    let now = Date(timeIntervalSince1970: 1_781_546_400)
    var utc: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = .gmt
        return result
    }
    var today: Date { utc.startOfDay(for: now) }

    func day(_ offset: Int, _ calendar: Calendar? = nil, from date: Date? = nil) -> Date {
        let calendar = calendar ?? utc
        return calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: date ?? now))!
    }

    func reading(_ metric: HealthMetric, _ value: Double, at date: Date, minutes: Double = 0,
                 source: String = "watch", motion: String? = nil, activityType: UInt? = nil) -> Reading {
        var item = Reading(metric: metric, date: date, end: date.addingTimeInterval(minutes * 60),
                           value: value, source: source, motion: motion)
        item.activityType = activityType
        return item
    }

    /// Seated heart rate every five minutes, skipping `busy` intervals.
    func restingHeart(from start: Date, to end: Date, bpm: Double = 60, source: String = "watch",
                      skipping busy: [DateInterval] = []) -> [Reading] {
        stride(from: start.timeIntervalSince1970, to: end.timeIntervalSince1970, by: 300).compactMap { time in
            let date = Date(timeIntervalSince1970: time)
            guard !busy.contains(where: { $0.contains(date) }) else { return nil }
            return reading(.heartRate, bpm, at: date, source: source, motion: "sedentary")
        }
    }

    /// A workout with heart rate every 30 seconds.
    func workout(at start: Date, minutes: Double = 60, bpm: Double? = 150, source: String = "watch",
                 activityType: UInt? = 37, motion: String? = nil) -> [Reading] {
        var items = [reading(.workouts, minutes, at: start, minutes: minutes, source: source, activityType: activityType)]
        if let bpm {
            items += stride(from: 0, to: minutes * 60, by: 30).map {
                reading(.heartRate, bpm, at: start.addingTimeInterval($0), source: source, motion: motion)
            }
        }
        return items
    }

    /// One full resting day plus an optional one-hour workout at 08:00.
    func trainingDay(_ offset: Int, workoutBPM: Double? = nil, resting: Double = 60) -> [Reading] {
        let start = day(offset)
        let end = min(now, day(offset + 1))
        let session = DateInterval(start: start.addingTimeInterval(8 * 3600), duration: 3600)
        var items = restingHeart(from: start, to: end, bpm: resting, skipping: workoutBPM == nil ? [] : [session])
        items.append(reading(.restingHeartRate, resting, at: start.addingTimeInterval(7 * 3600)))
        if let workoutBPM { items += workout(at: session.start, bpm: workoutBPM) }
        return items
    }

    func days(_ readings: [Reading], at date: Date? = nil, calendar: Calendar? = nil) -> [FitnessDay] {
        FitnessAnalytics.days(readings: readings, now: date ?? now, calendar: calendar ?? utc)
    }

    func entry(_ result: [FitnessDay], _ date: Date) throws -> FitnessDay {
        try #require(result.first { $0.date == date })
    }

    // MARK: - Scale

    @Test func strainScaleIsBoundedAndMonotonic() {
        #expect(FitnessAnalytics.strain(load: 0) == 0)
        #expect(FitnessAnalytics.strain(load: -5) == 0)
        #expect(FitnessAnalytics.strain(load: 100_000) == 21)
        let values = [1.0, 10, 50, 100, 200, 300].map { FitnessAnalytics.strain(load: $0) }
        #expect(values == values.sorted())
        #expect(Set(values).count == values.count)
        #expect(FitnessAnalytics.load(minutes: 60, reserve: 0) == 0)
        #expect(FitnessAnalytics.load(minutes: 60, reserve: 0.8) > 2 * FitnessAnalytics.load(minutes: 60, reserve: 0.4))
    }

    // MARK: - Days

    @Test func noReadingsProduceNoDays() {
        #expect(days([]).isEmpty)
    }

    @Test func daysAreContiguousLocalDaysAndMissingDataStaysNil() throws {
        let result = days([reading(.steps, 4000, at: day(-5).addingTimeInterval(3600)),
                           reading(.steps, 2500, at: day(-2).addingTimeInterval(3600))])
        #expect(result.map(\.date) == (-5...0).map { day($0) })
        #expect(result.allSatisfy { $0.strain == nil && $0.coverage == 0 && $0.workouts.isEmpty })
        let gap = try entry(result, day(-4))
        #expect(gap.steps == nil)
        #expect(gap.exerciseMinutes == nil)
        #expect(gap.activeEnergy == nil)
        #expect(gap.source == "No heart rate recorded")
        #expect(try entry(result, day(-5)).steps == 4000)
    }

    @Test func readingsOutsideTheWindowOrInvalidAreIgnored() throws {
        let result = days([reading(.steps, 100, at: day(-90)),
                           reading(.steps, 200, at: now.addingTimeInterval(60)),
                           reading(.steps, .nan, at: day(-1)),
                           reading(.heartRate, 300, at: day(-1).addingTimeInterval(60)),
                           reading(.workoutEffort, 12, at: day(-1)),
                           reading(.mindfulMinutes, 10, at: day(-3)),
                           reading(.steps, 50, at: day(-2))])
        #expect(result.count == 3)
        #expect(result.first?.date == day(-2))
        #expect(try entry(result, day(-1)).steps == nil)
        #expect(try entry(result, day(-1)).coverage == 0)
        let wide = days((0..<80).map { reading(.steps, 10, at: day(-$0).addingTimeInterval(60)) })
        #expect(wide.count == WellnessCalculator.lookbackDays)
    }

    @Test func restingDayHasNoStrainLoadAndAWorkoutRaisesIt() throws {
        let result = days(trainingDay(-2) + trainingDay(-1, workoutBPM: 150))
        let rest = try entry(result, day(-2))
        #expect(rest.strain == 0)
        #expect(rest.coverage > 0.99)
        #expect(rest.source.contains("Heart rate covers 100% of the day"))
        #expect(rest.source.contains("resting 60 and max 165 bpm"))

        let active = try entry(result, day(-1))
        let session = try #require(active.workouts.first)
        #expect(active.workouts.count == 1)
        #expect(session.activityType == 37)
        #expect(session.strainBasis == .heartRate)
        #expect(session.coverage == 1)
        // Samples are averaged per minute; the edges interpolate toward the seated readings either side.
        #expect(session.averageHR == 149.3)
        #expect(session.peakHR == 150)
        #expect(session.zoneMinutes.count == 5)
        // 150 bpm is (150 - 60) / (165 - 60) = 86% of reserve.
        #expect(session.zoneMinutes[3] == 59)
        #expect(session.zoneMinutes.reduce(0, +) == 59)
        let expected = FitnessAnalytics.strain(load: FitnessAnalytics.load(minutes: 59, reserve: 90.0 / 105))
        #expect(session.strain == expected)
        #expect(active.strain == expected)
        #expect(try #require(active.strain) > 14)
        #expect(try #require(active.strain) < 21)
    }

    @Test func harderWorkoutsAndLowerPersonalRestingRateGiveMoreStrain() throws {
        let easy = try #require(entry(days(trainingDay(-1, workoutBPM: 120)), day(-1)).strain)
        let hard = try #require(entry(days(trainingDay(-1, workoutBPM: 160)), day(-1)).strain)
        #expect(easy < hard)
        let fitter = try #require(entry(days(trainingDay(-1, workoutBPM: 150, resting: 50)), day(-1)).strain)
        let higherResting = try #require(entry(days(trainingDay(-1, workoutBPM: 150, resting: 80)), day(-1)).strain)
        #expect(higherResting < fitter)
    }

    @Test func gapsBetweenSamplesAreNotCounted() throws {
        let start = day(-1).addingTimeInterval(8 * 3600)
        let session = DateInterval(start: start, duration: 3600)
        let sparse = workout(at: start).filter { item in
            item.metric != .heartRate || item.date < start.addingTimeInterval(600)
                || item.date == start.addingTimeInterval(3570)
        }
        let rest = restingHeart(from: day(-1), to: day(0), skipping: [session])
        let full = try entry(days(trainingDay(-1, workoutBPM: 150)), day(-1))
        let partial = try entry(days(rest + sparse), day(-1))
        let summary = try #require(partial.workouts.first)
        #expect(summary.coverage < 0.2)
        #expect(summary.strain == nil)
        #expect(summary.strainBasis == nil)
        #expect(summary.zoneMinutes.reduce(0, +) == 9)
        let partialStrain = try #require(partial.strain)
        #expect(partialStrain > 0)
        #expect(partialStrain < (full.strain ?? 0))
        #expect(partial.coverage < full.coverage)
    }

    @Test func seatedHeartRateIsNotExertionButMovementIs() throws {
        func hours(_ motion: String?) -> [Reading] {
            let start = day(-1).addingTimeInterval(10 * 3600)
            let elevated = (0..<120).map { reading(.heartRate, 110, at: start.addingTimeInterval(Double($0) * 60), motion: motion) }
            let busy = DateInterval(start: start, duration: 7200)
            return restingHeart(from: day(-1), to: day(0), skipping: [busy]) + elevated
                + [reading(.restingHeartRate, 60, at: day(-1))]
        }
        let seated = try entry(days(hours("sedentary")), day(-1))
        let moving = try entry(days(hours("active")), day(-1))
        let unlabelled = try entry(days(hours(nil)), day(-1))
        #expect(seated.strain == 0)
        #expect(try #require(moving.strain) > 5)
        #expect(unlabelled.strain == moving.strain)
    }

    @Test func sparseDaysGetNoStrainButKeepActivity() throws {
        let start = day(-1).addingTimeInterval(9 * 3600)
        let result = days(restingHeart(from: start, to: start.addingTimeInterval(2 * 3600))
                          + [reading(.steps, 8000, at: start, minutes: 60), reading(.exerciseMinutes, 25, at: start, minutes: 25),
                             reading(.activeEnergy, 412.4, at: start, minutes: 60)])
        let sparse = try entry(result, day(-1))
        #expect(sparse.strain == nil)
        #expect(sparse.coverage > 0 && sparse.coverage < FitnessAnalytics.minimumDayCoverage)
        #expect(sparse.source.contains("too sparse for strain"))
        #expect(sparse.steps == 8000)
        #expect(sparse.exerciseMinutes == 25)
        #expect(sparse.activeEnergy == 412)
    }

    @Test func todayCoverageUsesOnlyElapsedTime() throws {
        let result = days(restingHeart(from: today, to: now) + [reading(.restingHeartRate, 60, at: today)])
        let current = try entry(result, today)
        #expect(result.last?.date == today)
        #expect(current.coverage > 0.99)
        #expect(current.strain == 0)
        #expect(current.source.contains("of the day so far"))
    }

    // MARK: - Effort and recovery

    @Test func effortFillsInWorkoutsWithoutHeartRate() throws {
        let start = day(-1).addingTimeInterval(8 * 3600)
        let session = workout(at: start, bpm: nil)
        let manual = reading(.workoutEffort, 7, at: start, minutes: 60)
        let estimated = reading(.estimatedWorkoutEffort, 4, at: start, minutes: 60)

        let both = try entry(days(session + [manual, estimated]), day(-1))
        let summary = try #require(both.workouts.first)
        #expect(summary.effort == 7)
        #expect(summary.strainBasis == .effort)
        #expect(summary.coverage == 0)
        #expect(summary.averageHR == nil)
        #expect(summary.zoneMinutes == [0, 0, 0, 0, 0])
        let expected = FitnessAnalytics.strain(load: FitnessAnalytics.load(minutes: 60, reserve: 0.7))
        #expect(summary.strain == expected)
        #expect(both.strain == expected)
        #expect(both.source.contains("effort score fills in 1 workout"))

        let estimatedOnly = try #require(entry(days(session + [estimated]), day(-1)).workouts.first)
        #expect(estimatedOnly.effort == 4)
        #expect(try #require(estimatedOnly.strain) < expected)

        let nothing = try entry(days(session), day(-1))
        #expect(nothing.workouts.first?.strain == nil)
        #expect(nothing.workouts.first?.effort == nil)
        #expect(nothing.strain == nil)
    }

    @Test func effortIsReportedButHeartRateWinsWhenCovered() throws {
        let items = trainingDay(-1, workoutBPM: 150)
            + [reading(.workoutEffort, 2, at: day(-1).addingTimeInterval(8 * 3600), minutes: 60)]
        let summary = try #require(entry(days(items), day(-1)).workouts.first)
        #expect(summary.effort == 2)
        #expect(summary.strainBasis == .heartRate)
        #expect(try summary.strain == entry(days(trainingDay(-1, workoutBPM: 150)), day(-1)).workouts.first?.strain)
    }

    @Test func recoveryPrefersRecordedValueThenMeasuresOneMinuteDrop() throws {
        let start = day(-1).addingTimeInterval(8 * 3600)
        let end = start.addingTimeInterval(3600)
        let recorded = days(workout(at: start) + [reading(.heartRateRecovery, 32, at: end.addingTimeInterval(60))])
        #expect(try entry(recorded, day(-1)).workouts.first?.recoveryHR == 32)

        let measured = days(workout(at: start) + [reading(.heartRate, 156, at: end.addingTimeInterval(-10)),
                                                  reading(.heartRate, 121, at: end.addingTimeInterval(62)),
                                                  reading(.heartRate, 130, at: end.addingTimeInterval(62), source: "other")])
        #expect(try entry(measured, day(-1)).workouts.first?.recoveryHR == 35)

        let missing = days(workout(at: start))
        #expect(try entry(missing, day(-1)).workouts.first?.recoveryHR == nil)
    }

    // MARK: - Deduplication

    @Test func duplicateSourcesAreNotDoubleCounted() throws {
        let single = trainingDay(-1, workoutBPM: 150)
        let copied = single.filter { $0.metric == .heartRate }.map {
            reading(.heartRate, $0.value, at: $0.date, source: "phone", motion: $0.motion)
        }
        let baseline = try entry(days(single), day(-1))
        let merged = try entry(days(single + copied), day(-1))
        #expect(merged.strain == baseline.strain)
        #expect(merged.coverage == baseline.coverage)
        #expect(merged.workouts == baseline.workouts)

        let start = day(-1).addingTimeInterval(9 * 3600)
        let activity = days([reading(.steps, 5000, at: start, minutes: 60, source: "watch"),
                             reading(.steps, 6000, at: start, minutes: 60, source: "phone"),
                             reading(.activeEnergy, 300, at: start, minutes: 60, source: "watch"),
                             reading(.activeEnergy, 280, at: start, minutes: 60, source: "other")])
        #expect(try entry(activity, day(-1)).steps == 6000)
        #expect(try entry(activity, day(-1)).activeEnergy == 300)
    }

    @Test func overlappingWorkoutsFromTwoAppsBecomeOne() throws {
        let start = day(-1).addingTimeInterval(8 * 3600)
        let items = workout(at: start, activityType: nil)
            + [reading(.workouts, 55, at: start.addingTimeInterval(120), minutes: 55, source: "other", activityType: 13),
               reading(.workouts, 20, at: start.addingTimeInterval(3 * 3600), minutes: 20, source: "other", activityType: 52)]
        let summaries = try entry(days(items), day(-1)).workouts
        #expect(summaries.count == 2)
        #expect(summaries.map(\.start) == [start, start.addingTimeInterval(3 * 3600)])
        #expect(summaries[0].end == start.addingTimeInterval(3600))
        #expect(summaries[0].activityType == 13)
        #expect(summaries[1].activityType == 52)
    }

    @Test func secondHeartRateSourceFillsMinutesTheFirstMissed() throws {
        let start = day(-1).addingTimeInterval(8 * 3600)
        let session = DateInterval(start: start, duration: 3600)
        let items = restingHeart(from: day(-1), to: day(0), skipping: [session])
            + workout(at: start, source: "strap") + [reading(.restingHeartRate, 60, at: day(-1))]
        let result = try entry(days(items), day(-1))
        #expect(result.source.contains("2 heart rate sources merged"))
        #expect(result.workouts.first?.strainBasis == .heartRate)
        #expect(try result.strain == entry(days(trainingDay(-1, workoutBPM: 150)), day(-1)).strain)
    }

    // MARK: - Calendar handling

    @Test func intervalsSplitAcrossMidnight() throws {
        let midnight = day(0)
        let result = days([reading(.steps, 1200, at: midnight.addingTimeInterval(-3600), minutes: 120),
                           reading(.exerciseMinutes, 30, at: midnight.addingTimeInterval(-1), minutes: 0)])
        #expect(try entry(result, day(-1)).steps == 600)
        #expect(try entry(result, day(0)).steps == 600)
        #expect(try entry(result, day(-1)).exerciseMinutes == 30)
        #expect(try entry(result, day(0)).exerciseMinutes == nil)
    }

    @Test(arguments: [
        // Clocks go back on 2026-11-01 (25-hour day) and forward on 2026-03-08 (23-hour day).
        (1_793_505_600.0, 1_793_638_800.0, 25.0),
        (1_772_949_600.0, 1_773_064_800.0, 23.0)
    ])
    func daylightSavingDaysUseTheirRealLength(dayStart: Double, nowTime: Double, hours: Double) throws {
        var newYork = Calendar(identifier: .gregorian)
        newYork.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        let changeDay = newYork.startOfDay(for: Date(timeIntervalSince1970: dayStart + 12 * 3600))
        let current = Date(timeIntervalSince1970: nowTime)
        let next = try #require(newYork.date(byAdding: .day, value: 1, to: changeDay))
        #expect(next.timeIntervalSince(changeDay) == hours * 3600)

        let lateEvening = next.addingTimeInterval(-30 * 60)
        let items = restingHeart(from: changeDay, to: next) + [
            reading(.restingHeartRate, 60, at: changeDay),
            reading(.steps, 700, at: lateEvening),
            reading(.steps, 1000, at: next.addingTimeInterval(-3600), minutes: 120)
        ]
        let result = days(items, at: current, calendar: newYork)
        #expect(result.allSatisfy { newYork.startOfDay(for: $0.date) == $0.date })
        #expect(zip(result, result.dropFirst()).allSatisfy { newYork.date(byAdding: .day, value: 1, to: $0.date) == $1.date })
        let changed = try #require(result.first { $0.date == changeDay })
        #expect(changed.coverage > 0.99)
        #expect(changed.coverage <= 1)
        #expect(changed.steps == 1200)
        #expect(result.first { $0.date == next }?.steps == 500)
        #expect(changed.strain == 0)
    }

    // MARK: - Target

    func history(_ strains: [Double?], endingBefore end: Date? = nil) -> [FitnessDay] {
        let last = end ?? today
        return strains.enumerated().map { index, strain in
            FitnessDay(date: utc.date(byAdding: .day, value: index - strains.count, to: last)!, strain: strain,
                       steps: nil, exerciseMinutes: nil, activeEnergy: nil, workouts: [], source: "test")
        }
    }

    @Test func targetNeedsSevenPriorDaysWithStrain() {
        #expect(FitnessAnalytics.target(days: history(Array(repeating: 10, count: 6)), recovery: 80, now: now, calendar: utc) == nil)
        let gappy = history(Array(repeating: nil, count: 20) + Array(repeating: 10, count: 6))
        #expect(FitnessAnalytics.target(days: gappy, recovery: 80, now: now, calendar: utc) == nil)
        let old = history(Array(repeating: 10, count: 20), endingBefore: day(-40))
        #expect(FitnessAnalytics.target(days: old, recovery: 80, now: now, calendar: utc) == nil)
        #expect(FitnessAnalytics.target(days: history(Array(repeating: 10, count: 7)), recovery: 80, now: now, calendar: utc) != nil)
    }

    @Test func targetFollowsPersonalLoadAndRecovery() throws {
        let past = history((0..<28).map { 8 + Double($0 % 5) })
        let low = try #require(FitnessAnalytics.target(days: past, recovery: 10, now: now, calendar: utc))
        let mid = try #require(FitnessAnalytics.target(days: past, recovery: nil, now: now, calendar: utc))
        let high = try #require(FitnessAnalytics.target(days: past, recovery: 95, now: now, calendar: utc))
        #expect(low.upperBound < mid.upperBound)
        #expect(mid.upperBound < high.upperBound)
        #expect(low.lowerBound < high.lowerBound)
        #expect(mid.contains(10))
        for range in [low, mid, high] {
            #expect(range.lowerBound >= 0)
            #expect(range.upperBound <= 13)
            #expect(range.upperBound - range.lowerBound >= 1)
        }
        let clamped = try #require(FitnessAnalytics.target(days: past, recovery: 500, now: now, calendar: utc))
        #expect(clamped == FitnessAnalytics.target(days: past, recovery: 100, now: now, calendar: utc))

        let lighter = history((0..<28).map { 3 + Double($0 % 3) })
        let lighterRange = try #require(FitnessAnalytics.target(days: lighter, recovery: 95, now: now, calendar: utc))
        #expect(lighterRange.upperBound < high.upperBound)
    }

    @Test func targetIgnoresTodayAndEasesAfterAHeavyWeek() throws {
        let steady = history(Array(repeating: 10, count: 21) + Array(repeating: 18, count: 7))
        #expect(FitnessAnalytics.target(days: steady, recovery: 50, now: now, calendar: utc) == 8...10)
        let withToday = steady + [FitnessDay(date: today, strain: 21, steps: nil, exerciseMinutes: nil,
                                             activeEnergy: nil, workouts: [], source: "test")]
        #expect(FitnessAnalytics.target(days: withToday, recovery: 50, now: now, calendar: utc) == 8...10)
        let flat = history(Array(repeating: 5, count: 28))
        #expect(FitnessAnalytics.target(days: flat, recovery: 100, now: now, calendar: utc) == 5...6)
        #expect(FitnessAnalytics.target(days: history(Array(repeating: 0, count: 28)), recovery: 0, now: now, calendar: utc) == 0...1)
    }

    @Test func outputRoundTripsThroughCodable() throws {
        let result = days(trainingDay(-2) + trainingDay(-1, workoutBPM: 150)
                          + [reading(.steps, 9000, at: day(-1).addingTimeInterval(36_000))])
        let decoded = try JSONDecoder().decode([FitnessDay].self, from: JSONEncoder().encode(result))
        #expect(decoded == result)
        #expect(result.contains { !$0.workouts.isEmpty })
    }

    @Test func outputIsIndependentOfInputOrder() {
        let items = trainingDay(-3) + trainingDay(-2, workoutBPM: 140) + trainingDay(-1, workoutBPM: 165)
            + [reading(.heartRate, 70, at: day(-2).addingTimeInterval(8 * 3600 + 15), source: "phone")]
        #expect(days(items) == days(items.reversed()))
    }
}
