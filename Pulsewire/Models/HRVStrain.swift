import Foundation

struct HRVReading: Sendable {
    let id: UUID
    let metric: HealthMetric
    let date: Date
    let milliseconds: Double
    let source: String
}

enum HRVStrain {
    static let freshness: TimeInterval = 90 * 60

    struct Estimate: Sendable {
        let sampleID: UUID
        let metric: HealthMetric
        let score: Int
        let baselineDays: Int
        let date: Date
        var expiresAt: Date { date.addingTimeInterval(HRVStrain.freshness) }
    }

    enum Result {
        case noRecentData
        case calibrating(days: Int)
        case ready(Estimate)
    }

    static func calculate(_ readings: [HRVReading], now: Date = .now, calendar: Calendar = .current) -> Result {
        let valid = readings.filter {
            $0.milliseconds.isFinite && $0.milliseconds > 0 && $0.date <= now.addingTimeInterval(5 * 60)
        }
        var baselineDays = 0
        var hasRecentData = false
        for metric in [HealthMetric.heartRateVariabilityRMSSD, .heartRateVariability] {
            guard let latest = valid.filter({ $0.metric == metric }).max(by: { $0.date < $1.date }),
                  now.timeIntervalSince(latest.date) < freshness else { continue }
            hasRecentData = true
            let minute = calendar.component(.hour, from: latest.date) * 60 + calendar.component(.minute, from: latest.date)
            var days: [Date: [Double]] = [:]
            for reading in valid where reading.metric == metric && reading.source == latest.source {
                let age = latest.date.timeIntervalSince(reading.date)
                guard age > 0, age <= 30 * 86_400,
                      !calendar.isDate(reading.date, inSameDayAs: latest.date) else { continue }
                let previousMinute = calendar.component(.hour, from: reading.date) * 60 + calendar.component(.minute, from: reading.date)
                let distance = abs(previousMinute - minute)
                guard min(distance, 1440 - distance) <= 180 else { continue }
                days[calendar.startOfDay(for: reading.date), default: []].append(reading.milliseconds)
            }
            baselineDays = max(baselineDays, days.count)
            guard days.count >= 7 else { continue }
            let baseline = days.values.map { values in
                let sorted = values.sorted()
                let middle = sorted.count / 2
                return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
            }
            let rank = baseline.reduce(0.0) { result, value in
                result + (value < latest.milliseconds ? 1 : value == latest.milliseconds ? 0.5 : 0)
            }
            let score = Int((100 * (1 - rank / Double(baseline.count))).rounded())
            return .ready(Estimate(sampleID: latest.id, metric: metric, score: score, baselineDays: days.count, date: latest.date))
        }
        return hasRecentData ? .calibrating(days: baselineDays) : .noRecentData
    }
}
