import Foundation
import Testing
@testable import Pulsewire

struct RecoveryAnalyticsTests {
    typealias Reading = WellnessCalculator.Reading

    struct Night {
        var sleep = 470
        var hrv: Double? = 50
        var heartRate: Double? = 55
        var source = "watch"
    }

    func calendar(_ zone: String = "GMT") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone) ?? .gmt
        return calendar
    }

    func wake(_ calendar: Calendar, month: Int = 11, day: Int = 30) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 7)))
    }

    func reading(_ metric: HealthMetric, _ value: Double, at date: Date, minutes: Double = 0,
                 source: String = "watch", motion: String? = nil) -> Reading {
        Reading(metric: metric, date: date, end: date.addingTimeInterval(minutes * 60), value: value,
                source: source, motion: motion)
    }

    func typical(_ index: Int) -> Night {
        Night(sleep: 450 + (index % 4) * 10, hrv: 50 + Double(index % 5) * 3, heartRate: 55 + Double(index % 3))
    }

    /// Index 0 is the latest night. Every night ends at 07:00 local time; sleep always comes from the watch.
    func history(_ count: Int, calendar: Calendar, lastWake: Date, night: (Int) -> Night) -> [Reading] {
        var rows: [Reading] = []
        for index in 0..<count {
            guard let wake = calendar.date(byAdding: .day, value: -index, to: lastWake) else { continue }
            let item = night(index)
            rows.append(reading(.sleepAnalysis, 3, at: wake.addingTimeInterval(-Double(item.sleep) * 60),
                                minutes: Double(item.sleep)))
            for minute in [300, 200, 100, 30] where minute < item.sleep {
                if let value = item.heartRate {
                    rows.append(reading(.heartRate, value, at: wake.addingTimeInterval(-Double(minute) * 60),
                                        source: item.source, motion: "sedentary"))
                }
            }
            for minute in [240, 120, 45] where minute < item.sleep {
                if let value = item.hrv {
                    rows.append(reading(.heartRateVariabilityRMSSD, value, at: wake.addingTimeInterval(-Double(minute) * 60),
                                        source: item.source))
                }
            }
        }
        return rows
    }

    func run(_ readings: [Reading], now: Date, calendar: Calendar, goal: Double = 8) -> [RecoveryDay] {
        let nights = SleepAnalytics.nights(readings: readings, now: now, calendar: calendar, goal: goal)
        return RecoveryAnalytics.days(readings: readings, nights: nights, now: now, calendar: calendar, goal: goal)
    }

    func scenario(_ calendar: Calendar, lastWake: Date) -> [Reading] {
        history(20, calendar: calendar, lastWake: lastWake) { index in
            switch index {
            case 0: Night(sleep: 400, hrv: 38, heartRate: 61)
            case 3: Night(sleep: 480, hrv: 66, heartRate: 53)
            default: typical(index)
            }
        }
    }

    @Test func morningsMatchSnapshotReadinessWithoutLookahead() throws {
        let calendar = calendar()
        let lastWake = try wake(calendar)
        let rows = scenario(calendar, lastWake: lastWake)
        let full = run(rows, now: lastWake.addingTimeInterval(2 * 3600), calendar: calendar)
        for index in [0, 3, 5] {
            let morning = try #require(calendar.date(byAdding: .day, value: -index, to: lastWake)).addingTimeInterval(2 * 3600)
            let readiness = try #require(WellnessCalculator.report(readings: rows, now: morning, calendar: calendar,
                                                                   sleepGoal: 8).snapshot.readiness)
            let partial = try #require(run(rows, now: morning, calendar: calendar).last)
            #expect(partial.date == calendar.startOfDay(for: morning))
            #expect(partial.score == readiness.score)
            // Later data never changes an earlier morning.
            #expect(full.first { $0.date == partial.date } == partial)
        }
    }

    @Test func scoreFollowsSleepHRVHeartRateAndGoal() throws {
        let calendar = calendar()
        let lastWake = try wake(calendar)
        let now = lastWake.addingTimeInterval(2 * 3600)
        let days = run(scenario(calendar, lastWake: lastWake), now: now, calendar: calendar)
        #expect(days.count == 20)
        let poor = try #require(days.last)
        let good = days[days.count - 4]
        #expect(try #require(poor.score) < #require(good.score))
        #expect(poor.factors.contains("Overnight HRV below your usual"))
        #expect(poor.factors.contains("Sleeping heart rate above your usual"))
        #expect(poor.factors.contains("Slept 6h 40m of 8h goal"))
        #expect(good.factors.contains("Met 8h sleep goal"))
        #expect(good.factors.contains("Overnight HRV above your usual"))
        #expect(poor.factors.count <= 6)
        let longGoal = try #require(run(scenario(calendar, lastWake: lastWake), now: now, calendar: calendar, goal: 10).last)
        #expect(try #require(longGoal.score) < #require(poor.score))
        #expect(poor.baselineNights == 19)

        let hrv = try #require(poor.vitals.first { $0.metric == .heartRateVariabilityRMSSD })
        #expect(hrv.value == 38)
        #expect(hrv.isBelowRange)
        #expect(hrv.source == "watch")
        let sleeping = try #require(poor.vitals.first { $0.metric == .heartRate })
        #expect(sleeping.value == 61)
        #expect(try #require(sleeping.low) < 55)
        #expect(try #require(sleeping.high) > 57)
        for day in days {
            #expect(day.score.map { (0...100).contains($0) } ?? true)
        }
    }

    @Test func missingSignalsDegradeInsteadOfInventingScores() throws {
        let calendar = calendar()
        let lastWake = try wake(calendar)
        let now = lastWake.addingTimeInterval(2 * 3600)

        let noHRV = try #require(run(history(12, calendar: calendar, lastWake: lastWake) { _ in Night(hrv: nil) },
                                     now: now, calendar: calendar).last)
        #expect(noHRV.score != nil)
        #expect(noHRV.factors.contains("Scored without overnight HRV"))
        #expect(!noHRV.vitals.contains { $0.metric == .heartRateVariabilityRMSSD })

        let calibrating = try #require(run(history(4, calendar: calendar, lastWake: lastWake) { typical($0) },
                                           now: now, calendar: calendar).last)
        #expect(calibrating.score == nil)
        #expect(calibrating.baselineNights == 3)
        #expect(calibrating.factors.contains("Calibrating: 3 of 7 nights"))
        #expect(calibrating.vitals.first { $0.metric == .heartRateVariabilityRMSSD }?.low == nil)

        let sleepOnly = history(12, calendar: calendar, lastWake: lastWake) { _ in Night(hrv: nil, heartRate: nil) }
        let unscored = try #require(run(sleepOnly, now: now, calendar: calendar).last)
        #expect(unscored.score == nil)
        #expect(unscored.factors.contains("No overnight heart data"))

        // Daily resting heart rate stands in when no overnight heart signal exists.
        func resting(today: Double) throws -> [Reading] {
            try sleepOnly + (0..<12).map { index in
                let day = try #require(calendar.date(byAdding: .day, value: -index, to: lastWake))
                return reading(.restingHeartRate, index == 0 ? today : 56 + Double(index % 3), at: day.addingTimeInterval(1800))
            }
        }
        let elevated = try #require(run(try resting(today: 66), now: now, calendar: calendar).last)
        let usual = try #require(run(try resting(today: 57), now: now, calendar: calendar).last)
        #expect(elevated.factors.contains("Resting heart rate above your usual"))
        #expect(usual.factors.contains("Resting heart rate near your usual"))
        #expect(try #require(elevated.score) < #require(usual.score))
    }

    @Test func gapsAndDaysWithoutSleepStayInTheCalendar() throws {
        let calendar = calendar()
        let lastWake = try wake(calendar)
        let rows = history(14, calendar: calendar, lastWake: lastWake) { typical($0) }.filter { item in
            // Remove night five entirely and record a resting heart rate that day instead.
            let gap = calendar.date(byAdding: .day, value: -5, to: lastWake) ?? lastWake
            return !(item.end <= gap && item.end > gap.addingTimeInterval(-10 * 3600))
        }
        let gapDay = calendar.startOfDay(for: try #require(calendar.date(byAdding: .day, value: -5, to: lastWake)))
        let days = run(rows + [reading(.restingHeartRate, 58, at: gapDay.addingTimeInterval(15 * 3600))],
                       now: lastWake.addingTimeInterval(3600), calendar: calendar)
        #expect(days.count == 14)
        let gap = try #require(days.first { $0.date == gapDay })
        #expect(gap.score == nil)
        #expect(gap.factors == ["No main sleep recorded"])
        #expect(gap.vitals.map(\.metric) == [.restingHeartRate])

        // Today stays in the calendar before its night is recorded.
        let lastNight = lastWake.addingTimeInterval(-10 * 3600)
        let early = run(rows.filter { $0.end <= lastNight }, now: lastWake.addingTimeInterval(3600), calendar: calendar)
        #expect(early.last?.date == calendar.startOfDay(for: lastWake))
        #expect(early.last?.score == nil)
        #expect(early.last?.vitals.isEmpty == true)
        #expect(early.last?.factors.isEmpty == true)
    }

    @Test func sourcesRecalibrateAfterADeviceChange() throws {
        let calendar = calendar()
        let lastWake = try wake(calendar)
        let now = lastWake.addingTimeInterval(2 * 3600)
        var rows = history(20, calendar: calendar, lastWake: lastWake) { index in
            index < 3 ? Night(hrv: 90, heartRate: 48, source: "new.watch") : typical(index)
        }
        let latest = try #require(run(rows, now: now, calendar: calendar).last)
        let hrv = try #require(latest.vitals.first { $0.metric == .heartRateVariabilityRMSSD })
        #expect(hrv.source == "new.watch")
        #expect(hrv.baselineDays == 2)
        #expect(hrv.low == nil && hrv.high == nil)
        #expect(latest.score == nil)
        #expect(latest.factors.contains("Calibrating: 2 of 7 nights"))

        // A second, less established source on the same night does not replace the primary one.
        rows = history(20, calendar: calendar, lastWake: lastWake) { typical($0) }
        let reference = try #require(run(rows, now: now, calendar: calendar).last)
        rows += [reading(.heartRateVariabilityRMSSD, 200, at: lastWake.addingTimeInterval(-3600), source: "ring"),
                 reading(.heartRateVariabilityRMSSD, 210, at: lastWake.addingTimeInterval(-1800), source: "ring")]
        let mixed = try #require(run(rows, now: now, calendar: calendar).last)
        #expect(mixed == reference)
    }

    @Test func daysFollowTheLocalCalendar() throws {
        let tokyo = calendar("Asia/Tokyo")
        let tokyoWake = try wake(tokyo)
        let days = run(history(10, calendar: tokyo, lastWake: tokyoWake) { typical($0) },
                       now: tokyoWake.addingTimeInterval(2 * 3600), calendar: tokyo)
        let latest = try #require(days.last)
        // 07:00 in Tokyo is the previous evening in UTC; the morning still belongs to the local day.
        #expect(latest.date == tokyo.startOfDay(for: tokyoWake))
        #expect(tokyo.component(.day, from: latest.date) == 30)
        #expect(latest.vitals.contains { $0.metric == .heartRateVariabilityRMSSD })
        #expect(days.count == 10)

        let newYork = calendar("America/New_York")
        let spring = try wake(newYork, month: 3, day: 20)
        let dst = run(history(20, calendar: newYork, lastWake: spring) { typical($0) },
                      now: spring.addingTimeInterval(3600), calendar: newYork)
        #expect(dst.count == 20)
        for (previous, current) in zip(dst, dst.dropFirst()) {
            #expect(current.date == newYork.startOfDay(for: current.date))
            #expect(newYork.dateComponents([.day], from: previous.date, to: current.date).day == 1)
        }
        #expect(dst.allSatisfy { $0.vitals.contains { $0.metric == .heartRate } })
        #expect(dst.last?.score != nil)
    }

    @Test func overnightVitalsUseTheWakeDayAndPersonalRanges() throws {
        let calendar = calendar()
        let lastWake = try wake(calendar)
        var rows = history(12, calendar: calendar, lastWake: lastWake) { typical($0) }
        for index in 0..<12 {
            let wake = try #require(calendar.date(byAdding: .day, value: -index, to: lastWake))
            let sleepStart = wake.addingTimeInterval(-Double(typical(index).sleep) * 60)
            rows += [
                reading(.respiratoryRate, index == 0 ? 17.5 : 14 + Double(index % 3) * 0.2, at: wake.addingTimeInterval(-7200)),
                reading(.bloodOxygen, 0.96 + Double(index % 2) * 0.01, at: wake.addingTimeInterval(-5400)),
                // Recorded across the night, starting the previous evening.
                reading(.sleepingWristTemperature, 35.8 + Double(index % 3) * 0.05,
                        at: sleepStart.addingTimeInterval(300), minutes: Double(typical(index).sleep) - 5),
                reading(.breathingDisturbances, 3, at: wake.addingTimeInterval(-60))
            ]
        }
        // Percent-scale oxygen is outside the fractional unit of the raw data and is ignored.
        rows.append(reading(.bloodOxygen, 97, at: lastWake.addingTimeInterval(-3000)))
        // A daytime spot check does not mix into a day that has overnight values.
        rows.append(reading(.bloodOxygen, 0.90, at: lastWake.addingTimeInterval(5 * 3600)))
        let days = run(rows, now: lastWake.addingTimeInterval(6 * 3600), calendar: calendar)
        #expect(days.count == 12)
        #expect(days.first?.date == calendar.startOfDay(for: try #require(calendar.date(byAdding: .day, value: -11, to: lastWake))))
        #expect(days.filter { $0.vitals.contains { $0.metric == .sleepingWristTemperature } }.count == 12)

        let latest = try #require(days.last)
        let respiratory = try #require(latest.vitals.first { $0.metric == .respiratoryRate })
        #expect(respiratory.isAboveRange)
        #expect(latest.factors.contains("Respiratory rate above your range"))
        let oxygen = try #require(latest.vitals.first { $0.metric == .bloodOxygen })
        #expect(oxygen.value == 0.96)
        #expect(try #require(oxygen.high) <= 1)
        #expect(try #require(oxygen.low) > 0.9)
        #expect(!oxygen.isBelowRange && !oxygen.isAboveRange)
        let temperature = try #require(latest.vitals.first { $0.metric == .sleepingWristTemperature })
        #expect(temperature.value == 35.8)
        #expect(temperature.baselineDays == 11)
        let order = latest.vitals.map(\.metric)
        #expect(order.prefix(2) == [.heartRateVariabilityRMSSD, .heartRate])
    }

    @Test func daytimeTrendsAppearOnlyWhenMeasured() throws {
        let calendar = calendar()
        let lastWake = try wake(calendar)
        var rows: [Reading] = []
        for index in 0..<10 {
            let wake = try #require(calendar.date(byAdding: .day, value: -index, to: lastWake))
            rows += [
                reading(.timeInDaylight, 30, at: wake.addingTimeInterval(3 * 3600), minutes: 30),
                reading(.timeInDaylight, 15, at: wake.addingTimeInterval(6 * 3600), minutes: 15),
                // Category samples carry no amount; the session length counts.
                reading(.mindfulMinutes, 0, at: wake.addingTimeInterval(4 * 3600), minutes: 10),
                reading(.walkingHeartRate, 95 + Double(index % 3), at: wake.addingTimeInterval(5 * 3600)),
                reading(.heartRateRecovery, 28, at: wake.addingTimeInterval(7 * 3600))
            ]
            if index.isMultiple(of: 2) { rows.append(reading(.vo2Max, 44 + Double(index) / 10, at: wake.addingTimeInterval(8 * 3600))) }
        }
        let days = run(rows, now: lastWake.addingTimeInterval(10 * 3600), calendar: calendar)
        #expect(days.count == 10)
        let latest = try #require(days.last)
        #expect(latest.score == nil)
        #expect(latest.vitals.first { $0.metric == .timeInDaylight }?.value == 45)
        #expect(latest.vitals.first { $0.metric == .mindfulMinutes }?.value == 10)
        #expect(latest.vitals.first { $0.metric == .heartRateRecovery }?.value == 28)
        #expect(latest.vitals.first { $0.metric == .walkingHeartRate }?.low != nil)
        #expect(latest.vitals.first { $0.metric == .vo2Max }?.value == 44)
        #expect(days[days.count - 2].vitals.contains { $0.metric == .vo2Max } == false)
        #expect(latest.vitals.first { $0.metric == .vo2Max }?.baselineDays == 4)
        #expect(latest.vitals.first { $0.metric == .vo2Max }?.low == nil)
    }

    @Test func baselinesIgnoreValuesOlderThanTheWindow() throws {
        let calendar = calendar()
        let lastWake = try wake(calendar)
        func resting(_ offsets: ClosedRange<Int>) -> [Reading] {
            offsets.compactMap { offset in
                calendar.date(byAdding: .day, value: -offset, to: lastWake).map { reading(.restingHeartRate, 55, at: $0) }
            } + [reading(.restingHeartRate, 60, at: lastWake)]
        }
        let stale = try #require(run(resting(70...79), now: lastWake, calendar: calendar).last?.vitals.first)
        #expect(stale.baselineDays == 0)
        #expect(stale.low == nil)
        let recent = try #require(run(resting(50...59), now: lastWake, calendar: calendar).last?.vitals.first)
        #expect(recent.baselineDays == 10)
        #expect(recent.low != nil)
    }

    @Test func invalidAndFutureReadingsAreIgnored() throws {
        let calendar = calendar()
        let lastWake = try wake(calendar)
        let now = lastWake.addingTimeInterval(2 * 3600)
        let rows = history(10, calendar: calendar, lastWake: lastWake) { typical($0) }
        let reference = run(rows, now: now, calendar: calendar)
        let noisy = rows + [
            reading(.heartRateVariabilityRMSSD, .nan, at: lastWake.addingTimeInterval(-3600)),
            reading(.heartRateVariabilityRMSSD, -4, at: lastWake.addingTimeInterval(-3500)),
            reading(.heartRate, 300, at: lastWake.addingTimeInterval(-3400)),
            reading(.heartRate, .infinity, at: lastWake.addingTimeInterval(-3300)),
            reading(.respiratoryRate, 15, at: now.addingTimeInterval(86_400)),
            reading(.sleepAnalysis, 3, at: now.addingTimeInterval(20 * 3600), minutes: 480),
            reading(.restingHeartRate, 55, at: now.addingTimeInterval(60))
        ]
        #expect(run(noisy, now: now, calendar: calendar) == reference)
        #expect(reference.last?.date == calendar.startOfDay(for: now))
        #expect(RecoveryAnalytics.days(readings: [], nights: [], now: now, calendar: calendar, goal: 8).isEmpty)
    }

    @Test func outputRoundTripsThroughCodable() throws {
        let calendar = calendar()
        let lastWake = try wake(calendar)
        let days = run(scenario(calendar, lastWake: lastWake), now: lastWake.addingTimeInterval(3600), calendar: calendar)
        let decoded = try JSONDecoder().decode([RecoveryDay].self, from: JSONEncoder().encode(days))
        #expect(decoded == days)
        #expect(decoded.last?.vitals.first?.metric == .heartRateVariabilityRMSSD)
    }

    @Test(.timeLimit(.minutes(1))) func denseHistoryStaysLinear() throws {
        let calendar = calendar()
        let lastWake = try wake(calendar)
        var rows = history(60, calendar: calendar, lastWake: lastWake) { typical($0) }
        for index in 0..<60 {
            let wake = try #require(calendar.date(byAdding: .day, value: -index, to: lastWake))
            for minute in stride(from: -480, to: 960, by: 5) {
                rows.append(reading(.heartRate, minute < 0 ? 56 : 75, at: wake.addingTimeInterval(Double(minute) * 60),
                                    motion: minute < 0 ? nil : "sedentary"))
            }
            for minute in stride(from: -480, to: 0, by: 30) {
                rows.append(reading(.respiratoryRate, 14, at: wake.addingTimeInterval(Double(minute) * 60)))
            }
        }
        let days = run(rows, now: lastWake.addingTimeInterval(3600), calendar: calendar)
        #expect(days.count == 60)
        #expect(days.last?.score != nil)
    }
}
