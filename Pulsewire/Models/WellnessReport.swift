import Foundation

/// Only the snapshot is part of the webhook contract. Keep the supporting measurements on device.
struct WellnessReport: Codable, Equatable, Sendable {
    var history: DailyHistory? = nil
    let snapshot: WellnessEstimates
    let stressDays: Int
    let sleepDays: Int
    let evidence: StressEvidence?
    let energy: EnergyBudget?
    let wake: Date?
    let intervals: [Interval]

    struct StressEvidence: Codable, Equatable, Sendable {
        let method: String
        let recentMS: Double
        let typicalMS: Double
        let sampleCount: Int
        let heartRate: Double?
        let typicalHeartRate: Double?
        let conflicting: Bool
    }

    struct EnergyBudget: Codable, Equatable, Sendable {
        let sleepMinutes: Int
        let goalMinutes: Int
        let shortfallMinutes: Int
        let morning: Int
        let awakeCost: Int
        let activityCost: Int
        let stressCost: Int
        let timing: Int
        let rest: Int
        let activitySource: String?
    }

    enum Interval: String, Codable, Sendable {
        case elevated, typical, restful, active, asleep, unknown

        var observed: Bool { self == .elevated || self == .typical || self == .restful }
    }
}

extension WellnessReport {
    // A fixed local afternoon makes the same example available even before granting Health access.
    static func example(calendar: Calendar = .current) -> WellnessReport {
        let now = calendar.date(from: DateComponents(year: 2026, month: 5, day: 15, hour: 16)) ?? .now
        var samples: [WellnessCalculator.Reading] = []
        for day in 0...28 {
            let wake = now.addingTimeInterval(-Double(day * 24 + 9) * 3600)
            func add(_ metric: HealthMetric, _ value: Double, minute: Int, length: Int = 0, motion: String? = nil) {
                let date = wake.addingTimeInterval(Double(minute * 60))
                samples.append(.init(metric: metric, date: date, end: date.addingTimeInterval(Double(length * 60)),
                                     value: value, source: "example", motion: motion))
            }
            let minutes = day == 0 ? 435 : 455 + (day % 5) * 8
            add(.sleepAnalysis, 3, minute: -minutes, length: minutes)
            for minute in [-345, -210, -100] {
                add(.heartRate, 54 + Double(day % 4), minute: minute)
                add(.heartRateVariabilityRMSSD, 55 + Double(day % 5), minute: minute)
            }
            add(.activeEnergy, day == 0 ? 270 : 480, minute: 60, length: 420)
            if day == 0 { add(.workouts, 30, minute: 75, length: 30) }
            for i in 0..<36 where day > 0 || ![2, 4, 12, 17, 22, 23, 30, 32].contains(i) {
                let elevated = day == 0 && (13...16).contains(i)
                let calm = day == 0 && (24...28).contains(i)
                let recent = day == 0 && i > 32
                let hrv = elevated ? 31.0 : calm ? 65.0 : recent ? 40.0 : 44 + Double(day % 5)
                let hr = elevated ? 79.0 : calm ? 60.0 : recent ? 70.0 : 64 + Double(day % 4)
                add(.heartRateVariabilityRMSSD, hrv, minute: 15 * i + 8)
                add(.heartRate, hr, minute: 15 * i + 8, motion: "sedentary")
            }
        }
        return WellnessCalculator.report(readings: samples, now: now, calendar: calendar)
    }
}
