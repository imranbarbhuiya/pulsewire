import Testing
import Foundation
@testable import Pulsewire

struct SleepAnalyticsTests {
    static let watch = "synthetic.watch"
    static let phone = "synthetic.phone"

    var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = .gmt
        return result
    }

    var london: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(identifier: "Europe/London")!
        return result
    }

    /// December 2026 in the given calendar, `hour` may exceed 24 or be fractional.
    func at(_ day: Int, _ hour: Double, month: Int = 12, in calendar: Calendar? = nil) -> Date {
        let calendar = calendar ?? self.calendar
        let midnight = calendar.date(from: DateComponents(year: 2026, month: month, day: day))!
        return midnight.addingTimeInterval(hour * 3600)
    }

    func stage(_ code: Int, _ start: Date, _ end: Date, source: String = watch) -> WellnessCalculator.Reading {
        .init(metric: .sleepAnalysis, date: start, end: end, value: Double(code), source: source, motion: nil)
    }

    /// Stages for the night before `day`, hours relative to midnight of `day`.
    func night(_ day: Int, _ parts: [(Int, Double, Double)], source: String = watch) -> [WellnessCalculator.Reading] {
        parts.map { stage($0.0, at(day, $0.1), at(day, $0.2), source: source) }
    }

    func nights(_ readings: [WellnessCalculator.Reading], now: Date? = nil, goal: Double = 8) -> [SleepNight] {
        SleepAnalytics.nights(readings: readings, now: now ?? at(10, 12), calendar: calendar, goal: goal)
    }

    var stagedNight: [WellnessCalculator.Reading] {
        night(10, [(0, -1.5, 7.25), (3, -1, 1), (2, 1, 1 + 10 / 60), (4, 1 + 10 / 60, 3),
                   (2, 3, 3 + 3 / 60), (5, 3 + 3 / 60, 5), (3, 5, 7)])
    }

    // MARK: Nights

    @Test func resolvesStagesInterruptionsAndPerformance() throws {
        let result = try #require(nights(stagedNight).first)
        #expect(result.wakeDay == at(10, 0))
        #expect(result.start == at(10, -1))
        #expect(result.end == at(10, 7))
        #expect(result.minutes == 467)
        #expect(result.awakeMinutes == 13)
        #expect(result.interruptions == 1)
        #expect(result.efficiency == 97)
        #expect(result.performance == 97)
        #expect(result.stages.map(\.code) == [3, 2, 4, 2, 5, 3])
        #expect(result.napMinutes == 0)
    }

    @Test func performanceTracksGoal() throws {
        let short = night(10, [(3, 1, 5)])
        let result = try #require(nights(short, goal: 8).first)
        #expect(result.minutes == 240)
        #expect(result.performance == 58)
        #expect(try #require(nights(short, goal: 4).first).performance == 100)
    }

    @Test func overlappingSourcesAreNotDoubleCounted() throws {
        let phone = night(10, [(1, -1, 7)], source: Self.phone)
        let result = try #require(nights(stagedNight + phone + stagedNight).first)
        #expect(nights(stagedNight + phone).count == 1)
        #expect(result.minutes == 467)
        #expect(!result.stages.contains { $0.code == 1 })
    }

    @Test func otherSourceFillsOnlyTimeTheStagedSourceMissed() throws {
        let watch = night(10, [(3, -1, 3)])
        let phone = night(10, [(1, -70.0 / 60, 7)], source: Self.phone)
        let result = try #require(nights(watch + phone).first)
        #expect(result.start == at(10, -70.0 / 60))
        #expect(result.minutes == 490)
        #expect(result.stages.map(\.code) == [1, 3, 1])
    }

    @Test func inBedOnlySourcesAndOddValuesAreIgnored() {
        let inBed = night(10, [(0, -2, 8)], source: Self.phone)
        let invalid = [stage(7, at(10, -1), at(10, 7)), stage(3, at(10, 7), at(10, 6))]
            + [WellnessCalculator.Reading(metric: .sleepAnalysis, date: at(10, -1), end: at(10, 7),
                                          value: 3.5, source: Self.watch, motion: nil)]
        #expect(nights(inBed + invalid).isEmpty)
    }

    @Test func napsAttachToTheirWakeDayAndNeverFormNightsAlone() throws {
        let readings = night(10, [(3, -1, 7), (3, 14, 14 + 40.0 / 60)]) + night(8, [(3, 14, 14.5)])
        let result = nights(readings, now: at(10, 20))
        #expect(result.count == 1)
        #expect(result[0].napMinutes == 40)
        #expect(result[0].minutes == 480)
    }

    @Test func shortGapsInterruptAndLongGapsSplitEpisodes() throws {
        let readings = night(7, [(3, -1, 3), (3, 3.5, 7)]) + night(6, [(3, -2, 0.5), (3, 3, 7)])
        let result = nights(readings)
        #expect(result.map(\.wakeDay) == [at(6, 0), at(7, 0)])
        #expect(result[0].minutes == 240)
        #expect(result[0].napMinutes == 150)
        #expect(result[1].minutes == 450)
        #expect(result[1].awakeMinutes == 30)
        #expect(result[1].interruptions == 1)
    }

    @Test func futureSamplesAreClippedOrDropped() throws {
        let now = at(10, 6)
        let readings = night(10, [(3, -1, 8)]) + night(10, [(5, 6.5, 7)], source: Self.phone)
        let result = try #require(nights(readings, now: now).first)
        #expect(result.end == now)
        #expect(result.minutes == 420)
    }

    @Test func historyIsOldestFirstAndBoundedByLookback() {
        let readings = night(9, [(3, -1, 7)]) + night(3, [(3, -1, 7)]) + night(7, [(3, -1, 7)])
            + [stage(3, at(10, -1).addingTimeInterval(-70 * 86_400), at(10, 7).addingTimeInterval(-70 * 86_400))]
        #expect(nights(readings).map(\.wakeDay) == [at(3, 0), at(7, 0), at(9, 0)])
    }

    @Test func daylightSavingNightUsesElapsedTime() throws {
        // Clocks go back at 02:00 on 25 October, so 23:00 to 07:00 local is nine hours.
        let start = london.date(from: DateComponents(year: 2026, month: 10, day: 24, hour: 23))!
        let end = london.date(from: DateComponents(year: 2026, month: 10, day: 25, hour: 7))!
        let result = try #require(SleepAnalytics.nights(
            readings: [stage(3, start, end)], now: at(25, 12, month: 10, in: london),
            calendar: london, goal: 8).first)
        #expect(result.minutes == 540)
        #expect(result.wakeDay == london.startOfDay(for: end))
    }

    @Test func nightsRoundTripThroughJSON() throws {
        let original = nights(stagedNight)
        let decoded = try JSONDecoder().decode([SleepNight].self, from: JSONEncoder().encode(original))
        #expect(decoded == original)
    }

    // MARK: Plan

    func made(_ day: Int, minutes: Int, naps: Int = 0) -> SleepNight {
        let end = at(day, 7)
        return SleepNight(wakeDay: at(day, 0), start: end.addingTimeInterval(-Double(minutes) * 60), end: end,
                          minutes: minutes, napMinutes: naps, awakeMinutes: 0, interruptions: 0,
                          efficiency: 100, performance: 100, stages: [])
    }

    func plan(_ nights: [SleepNight], now: Date? = nil, goal: Double = 8, wake: Int = 7 * 60,
              strain: Double? = nil) -> SleepPlan {
        SleepAnalytics.plan(nights: nights, now: now ?? at(10, 12), calendar: calendar, goal: goal,
                            wakeMinutes: wake, strain: strain)
    }

    @Test func restedPlanTargetsGoalForTomorrow() {
        let result = plan((4...10).map { made($0, minutes: 480) })
        #expect(result.wake == at(11, 7))
        #expect(result.bedtime == at(10, 23))
        #expect(result.targetMinutes == 480)
        #expect(result.debtMinutes == 0)
        #expect(result.outstandingDebtMinutes == 0)
        #expect(result.activityMinutes == 0)
        #expect(result.napCreditMinutes == 0)
    }

    @Test func shortfallStrainAndNapsAreBounded() {
        let nights = (4...9).map { made($0, minutes: 360) } + [made(10, minutes: 360, naps: 60)]
        let result = plan(nights, strain: 21)
        #expect(result.outstandingDebtMinutes == 448)
        #expect(result.debtMinutes == 90)
        #expect(result.activityMinutes == 30)
        #expect(result.napCreditMinutes == 40)
        #expect(result.targetMinutes == 560)
        #expect(result.bedtime == at(11, 7).addingTimeInterval(-560 * 60))
    }

    @Test func recentShortfallAndModerateStrainAddTime() {
        let result = plan((4...9).map { made($0, minutes: 480) } + [made(10, minutes: 420)], strain: 15.5)
        #expect(result.debtMinutes == 20)
        #expect(result.activityMinutes == 23)
        #expect(result.targetMinutes == 523)
    }

    @Test func missingNightsAreNotTreatedAsShortSleep() {
        #expect(plan([made(7, minutes: 480)]).debtMinutes == 0)
        #expect(plan([]).targetMinutes == 480)
    }

    @Test func wakesTodayWhenTheNightHasNotEndedYet() {
        let result = plan((4...9).map { made($0, minutes: 480) }, now: at(10, 2))
        #expect(result.wake == at(10, 7))
        #expect(result.bedtime == at(9, 23))
    }

    @Test func inputsAreSanitized() {
        #expect(plan([], goal: .nan).goalMinutes == 480)
        #expect(plan([], goal: 20).goalMinutes == 720)
        #expect(plan([], wake: 5000).wake == at(10, 0).addingTimeInterval(1439 * 60))
        #expect(plan([], strain: .infinity).activityMinutes == 0)
    }

    @Test func planAcrossDaylightSavingKeepsLocalWakeAndElapsedTarget() {
        let now = at(28, 20, month: 3, in: london)
        let result = SleepAnalytics.plan(nights: [], now: now, calendar: london, goal: 8, wakeMinutes: 7 * 60, strain: nil)
        let wake = london.dateComponents([.day, .hour, .minute], from: result.wake)
        #expect(wake.day == 29 && wake.hour == 7 && wake.minute == 0)
        #expect(result.wake.timeIntervalSince(result.bedtime) == 480 * 60)
        #expect(london.component(.hour, from: result.bedtime) == 22)
    }
}
