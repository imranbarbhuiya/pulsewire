import Foundation

/// Rebuild the rolling window from Health on refresh, so edits and deletions remove old values.
struct DailyHistory: Codable, Equatable, Sendable {
    let asOf: Date
    let goal: Double
    let nights: [SleepNight]
    let fitness: [FitnessDay]
    let recovery: [RecoveryDay]
    let latest: [String: Date]

    static func report(readings: [WellnessCalculator.Reading], now: Date, calendar: Calendar = .current,
                       goal: Double) -> WellnessReport {
        var result = WellnessCalculator.report(readings: readings, now: now, calendar: calendar, sleepGoal: goal)
        // Exclude a main sleep cut off at the refresh time while a source still reports it in progress.
        let ongoingSleep = readings.contains {
            $0.metric == .sleepAnalysis && $0.date < now && $0.end > now && [1, 3, 4, 5].contains($0.value)
        }
        let nights = SleepAnalytics.nights(readings: readings, now: now, calendar: calendar, goal: goal)
            .filter { !ongoingSleep || $0.end < now }
        var latest: [String: Date] = [:]
        for item in readings where item.end <= now && item.end >= item.date && item.value.isFinite {
            let key = item.metric.rawValue
            latest[key] = max(latest[key] ?? .distantPast, item.end)
        }
        result.history = Self(asOf: now, goal: goal, nights: nights,
            fitness: FitnessAnalytics.days(readings: readings, now: now, calendar: calendar),
            recovery: RecoveryAnalytics.days(readings: readings, nights: nights, now: now, calendar: calendar, goal: goal),
            latest: latest)
        return result
    }

    func day(_ date: Date) -> RecoveryDay? {
        recovery.last { Calendar.current.isDate($0.date, inSameDayAs: date) }
    }

    func activity(_ date: Date) -> FitnessDay? {
        fitness.last { Calendar.current.isDate($0.date, inSameDayAs: date) }
    }

    func night(_ date: Date) -> SleepNight? {
        nights.last { Calendar.current.isDate($0.end, inSameDayAs: date) }
    }

    func sleepPlan(now: Date, wakeMinutes: Int) -> SleepPlan {
        SleepAnalytics.plan(nights: nights, now: now, calendar: .current, goal: goal,
                            wakeMinutes: wakeMinutes, strain: activity(now)?.strain)
    }

    func target(_ date: Date) -> ClosedRange<Double>? {
        FitnessAnalytics.target(days: fitness, recovery: day(date)?.score, now: date, calendar: .current)
    }

    func points(_ measure: Trend, ending end: Date, days: Int) -> [TrendPoint] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: end)
        return (0..<days).reversed().compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            let value: Double? = switch measure {
            case .recovery: day(date)?.score.map(Double.init)
            case .sleep: night(date).map { Double($0.minutes) / 60 }
            case .strain: activity(date)?.strain
            case .steps: activity(date)?.steps.map(Double.init)
            case .exercise: activity(date)?.exerciseMinutes.map(Double.init)
            case .vital(let metric): day(date)?.vitals.first { $0.metric == metric }?.value
            }
            return value.map { TrendPoint(date: date, value: $0) }
        }
    }
}

struct TrendPoint: Identifiable {
    let date: Date
    let value: Double
    var id: Date { date }
}

enum Trend: Hashable {
    case recovery, sleep, strain, steps, exercise, vital(HealthMetric)

    var title: String {
        switch self {
        case .recovery: "Recovery"
        case .sleep: "Sleep"
        case .strain: "Strain"
        case .steps: "Steps"
        case .exercise: "Exercise"
        case .vital(.heartRate): "Sleeping heart rate"
        case .vital(.heartRateVariability): "HRV (SDNN)"
        case .vital(let metric): metric.rawValue
        }
    }

    func formatted(_ value: Double) -> String {
        let unit: String = switch self {
        case .sleep: " h"
        case .exercise, .vital(.timeInDaylight), .vital(.mindfulMinutes): " min"
        case .vital(.restingHeartRate), .vital(.heartRate), .vital(.heartRateRecovery), .vital(.walkingHeartRate): " bpm"
        case .vital(.heartRateVariability), .vital(.heartRateVariabilityRMSSD): " ms"
        case .vital(.respiratoryRate): " /min"
        case .vital(.sleepingWristTemperature): " °C"
        case .vital(.vo2Max): " mL/kg/min"
        case .vital(.bloodOxygen), .recovery: "%"
        default: ""
        }
        if self == .steps { return value.formatted(.number.precision(.fractionLength(0))) }
        let shown = self == .vital(.bloodOxygen) ? value * 100 : value
        return shown.formatted(.number.precision(.fractionLength(0...1))) + unit
    }
}

extension DailyHistory {
    static func sample(now: Date = .now, calendar: Calendar = .current) -> WellnessReport {
        let time = calendar.date(bySettingHour: 16, minute: 0, second: 0, of: now) ?? now
        var rows: [WellnessCalculator.Reading] = []
        for day in 0..<60 {
            guard let date = calendar.date(byAdding: .day, value: -day, to: time) else { continue }
            let wake = date.addingTimeInterval(Double(-540 + (day * 13 % 45)) * 60)
            func add(_ metric: HealthMetric, _ value: Double, _ minute: Int, _ length: Int = 0,
                     _ motion: String? = nil, type: UInt? = nil) {
                let start = wake.addingTimeInterval(Double(minute * 60))
                rows.append(.init(metric: metric, date: start, end: start.addingTimeInterval(Double(length * 60)),
                                  value: value, source: "sample", motion: motion, activityType: type))
            }
            let variation = Double((day * 7) % 13)
            let total = 448 + (day * 17 % 68) - (day % 4 == 1 ? 80 : 0)
            var cursor = -total
            for cycle in 0..<5 {
                let size = cycle == 4 ? -cursor : total / 5
                let deep = 25 - cycle * 5
                let rem = 10 + cycle * 5
                let awake = cycle == 2 ? 8 : 0
                let core = size - deep - rem - awake
                add(.sleepAnalysis, 3, cursor, core)
                add(.sleepAnalysis, 4, cursor + core, deep)
                if awake > 0 { add(.sleepAnalysis, 2, cursor + core + deep, awake) }
                add(.sleepAnalysis, 5, cursor + size - rem, rem)
                cursor += size
            }
            for minute in [-340, -265, -145, -90] {
                add(.heartRate, 51 + variation * 0.6, minute)
                add(.heartRateVariabilityRMSSD, 61 - variation, minute)
            }
            add(.bloodOxygen, 0.98 - variation / 1000, -70)
            add(.respiratoryRate, 14 + variation / 10, -50)
            add(.sleepingWristTemperature, 35.8 + variation / 30, -110)
            add(.restingHeartRate, 55 + variation * 0.4, 25)
            add(.vo2Max, 48 - Double(day) / 18, 165)
            add(.timeInDaylight, 42 + variation, 60, 60)
            add(.walkingHeartRate, 88 + variation, 78)
            add(.steps, 7400 + variation * 200, 85, 60)
            add(.activeEnergy, 388 + variation * 12, 55, 370)
            let length = 36 + (day * 13 % 24)
            add(.exerciseMinutes, Double(length), 90, length)
            add(.workouts, Double(length), 90, length, type: day.isMultiple(of: 2) ? 37 : 13)
            for m in 0...length {
                add(.heartRate, 134 + variation + 21 * sin(Double(m) / 6), 90 + m, 0, "active")
            }
            add(.heartRateRecovery, 29 + variation, 91 + length)
            for i in 0..<36 where !(5...10).contains(i) && ![3, 12, 17, 22, 30].contains(i) {
                let shift = day == 0 ? ((14...16).contains(i) ? 15.0 : (24...28).contains(i) ? -12 : i > 32 ? 5 : 0) : 0
                add(.heartRateVariabilityRMSSD, 48 - shift, i * 15 + 6)
                add(.heartRate, 65 + shift, i * 15 + 6, 0, "sedentary")
            }
        }
        return report(readings: rows, now: time, calendar: calendar, goal: 8)
    }
}
