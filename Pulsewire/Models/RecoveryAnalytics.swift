import Foundation

/// One local calendar day of recovery history, keyed to the morning the main sleep ended.
struct RecoveryDay: Codable, Equatable, Sendable {
    let date: Date
    /// Morning recovery 0...100. Nil until the day has a main sleep and a calibrated overnight heart signal.
    let score: Int?
    /// Short drivers, largest effect first, followed by notes about missing or shifted signals.
    let factors: [String]
    let vitals: [VitalReading]
    /// Earlier nights (at most 60 days old) behind the overnight heart comparison.
    var baselineNights = 0
}

/// A day's value in the units of the raw data, with a personal range from up to 60 earlier
/// days measured by the same source. `.heartRate` is the sleeping heart rate.
struct VitalReading: Codable, Equatable, Sendable {
    let metric: HealthMetric
    let value: Double
    let low: Double?
    let high: Double?
    var source: String? = nil
    var baselineDays = 0

    var isBelowRange: Bool { low.map { value < $0 } ?? false }
    var isAboveRange: Bool { high.map { value > $0 } ?? false }
}

/// Builds a daily history in one pass over the readings: each night and day is summarized once,
/// then every morning compares itself with the summaries of the 60 days before it.
enum RecoveryAnalytics {
    static let baselineWindowDays = WellnessCalculator.baselineWindowDays
    static let minimumBaselineDays = 7
    static let historyLimitDays = 366

    // Matches the 1.5 robust deviations the snapshot treats as a shift from baseline.
    private static let rangeWidth = 1.5
    private static let hrvMethods: [HealthMetric] = [.heartRateVariabilityRMSSD, .heartRateVariability]

    static func days(readings: [WellnessCalculator.Reading], nights: [SleepNight], now: Date,
                     calendar: Calendar, goal: Double) -> [RecoveryDay] {
        let context = Context(readings: readings, nights: nights, now: now, calendar: calendar, goal: goal)
        let today = calendar.startOfDay(for: now)
        guard let earliest = context.earliestDay else { return [] }
        let limit = calendar.date(byAdding: .day, value: -(historyLimitDays - 1), to: today).map(calendar.startOfDay) ?? today
        let first = max(earliest, limit)
        var result: [RecoveryDay] = []
        var offset = 0
        // Count from the first day each time so DST and missing midnights cannot drift the dates.
        while offset < historyLimitDays + 2,
              let next = calendar.date(byAdding: .day, value: offset, to: first).map(calendar.startOfDay), next <= today {
            offset += 1
            if let last = result.last?.date, next <= last { continue }
            result.append(context.day(next))
        }
        return result
    }

    private struct Point {
        let date: Date
        let value: Double
        let source: String
        let motion: String?
    }

    private struct Entry {
        let day: Date
        let source: String
        let value: Double
    }

    private struct Span {
        let start: Date
        let end: Date
    }

    private struct Night {
        let day: Date
        let start: Date
        let end: Date
        let minutes: Int
        let interruptions: Int
        /// Nil when the night has no stage detail, so the whole window counts as asleep.
        let asleep: [Span]?

        func isAsleep(_ date: Date) -> Bool {
            guard date >= start, date < end else { return false }
            return asleep?.contains { $0.start <= date && date < $0.end } ?? true
        }
    }

    /// One value per day, from the highest ranked source measured that day.
    private struct Series {
        let entries: [Entry]
        let byDay: [Date: Entry]

        init(_ entries: [Entry]) {
            self.entries = entries.sorted { $0.day < $1.day }
            byDay = Dictionary(entries.map { ($0.day, $0) }, uniquingKeysWith: { first, _ in first })
        }

        /// Earlier days from the same source, oldest first. A new device recalibrates instead of mixing.
        func prior(_ entry: Entry, since start: Date) -> [Entry] {
            var low = 0
            var high = entries.count
            while low < high {
                let mid = (low + high) / 2
                if entries[mid].day < start { low = mid + 1 } else { high = mid }
            }
            var result: [Entry] = []
            for item in entries[low...] {
                if item.day >= entry.day { break }
                if item.source == entry.source { result.append(item) }
            }
            return result
        }
    }

    private enum Aggregate { case median, total }

    private struct Spec {
        let metric: HealthMetric
        let floor: Double
        var aggregate = Aggregate.median
        /// Set for overnight vitals, which belong to the morning the night ended and can flag a shift.
        var label: String? = nil
        var overnight: Bool { label != nil }
    }

    private static let specs: [Spec] = [
        .init(metric: .restingHeartRate, floor: 3),
        .init(metric: .respiratoryRate, floor: 1, label: "Respiratory rate"),
        .init(metric: .bloodOxygen, floor: 0.01, label: "Blood oxygen"),
        .init(metric: .sleepingWristTemperature, floor: 0.2, label: "Wrist temperature"),
        .init(metric: .breathingDisturbances, floor: 2, label: "Breathing disturbances"),
        .init(metric: .vo2Max, floor: 1),
        .init(metric: .walkingHeartRate, floor: 3),
        .init(metric: .heartRateRecovery, floor: 3),
        .init(metric: .timeInDaylight, floor: 10, aggregate: .total),
        .init(metric: .mindfulMinutes, floor: 5, aggregate: .total)
    ]

    /// Caches the current local day, so sorted samples rarely ask the calendar again.
    private struct DayFinder {
        let calendar: Calendar
        private var start = Date.distantFuture
        private var end = Date.distantPast

        init(_ calendar: Calendar) { self.calendar = calendar }

        mutating func day(_ date: Date) -> Date {
            if date >= start && date < end { return start }
            start = calendar.startOfDay(for: date)
            end = calendar.date(byAdding: .day, value: 1, to: start).map(calendar.startOfDay) ?? start.addingTimeInterval(86_400)
            if end <= start { end = start.addingTimeInterval(86_400) }
            return start
        }
    }

    private struct Context {
        let calendar: Calendar
        let goal: Double
        let nights: [Date: Night]
        let overnight: [HealthMetric: Series]
        let daily: [HealthMetric: Series]
        let earliestDay: Date?

        init(readings: [WellnessCalculator.Reading], nights rawNights: [SleepNight], now: Date,
             calendar: Calendar, goal: Double) {
            self.calendar = calendar
            self.goal = min(10, max(6, goal.isFinite ? goal : 8))
            var finder = DayFinder(calendar)

            let windows = rawNights.filter { $0.end > $0.start && $0.end <= now }.sorted { $0.start < $1.start }
            var main: [Date: Night] = [:]
            // Sleep analytics already chose one main sleep per wake day; keep the longest if given more.
            for night in windows where night.minutes > 0 {
                let day = finder.day(night.end)
                if let existing = main[day], existing.minutes >= night.minutes { continue }
                let asleep = night.stages.isEmpty ? nil : night.stages
                    .filter { $0.isAsleep && $0.end > $0.start }
                    .map { Span(start: $0.start, end: $0.end) }
                main[day] = Night(day: day, start: night.start, end: night.end, minutes: night.minutes,
                                  interruptions: night.interruptions, asleep: asleep)
            }
            nights = main
            let mainNights = main.values.sorted { $0.start < $1.start }

            var points: [HealthMetric: [Point]] = [:]
            for item in readings {
                if let point = RecoveryAnalytics.point(item, now: now) { points[item.metric, default: []].append(point) }
            }
            for metric in points.keys { points[metric]?.sort { $0.date < $1.date } }
            var ranks: [HealthMetric: [String: Int]] = [:]
            for (metric, items) in points { ranks[metric] = RecoveryAnalytics.ranks(items, finder: &finder) }

            var overnight: [HealthMetric: Series] = [:]
            for metric in hrvMethods + [.heartRate] {
                guard let items = points[metric] else { continue }
                // Sleeping heart rate needs a few samples, as in the snapshot.
                overnight[metric] = RecoveryAnalytics.overnight(items, nights: mainNights, rank: ranks[metric] ?? [:],
                                                                minimum: metric == .heartRate ? 3 : 1)
            }
            self.overnight = overnight

            let sleepWindows = windows.map { Span(start: $0.start.addingTimeInterval(-30 * 60), end: $0.end) }
            var daily: [HealthMetric: Series] = [:]
            for spec in specs {
                guard let items = points[spec.metric] else { continue }
                daily[spec.metric] = RecoveryAnalytics.daily(items, spec: spec, rank: ranks[spec.metric] ?? [:],
                                                             windows: spec.overnight ? sleepWindows : [], finder: &finder)
            }
            self.daily = daily

            let firstDays = [main.keys.min()] + (Array(overnight.values) + Array(daily.values)).map { $0.entries.first?.day }
            earliestDay = firstDays.compactMap { $0 }.min()
        }

        func day(_ date: Date) -> RecoveryDay {
            let since = shifted(date, by: -baselineWindowDays)
            let weekStart = shifted(date, by: -6)
            var vitals: [VitalReading] = []
            var drivers: [(impact: Double, text: String)] = []
            var notes: [String] = []
            var baselineNights = 0
            var hasHeartSignal = false

            // Overnight HRV: prefer a method with a baseline, then RMSSD over SDNN.
            let hrvCandidates = hrvMethods.compactMap { metric -> (metric: HealthMetric, tonight: Entry, prior: [Entry])? in
                guard let series = overnight[metric], let tonight = series.byDay[date] else { return nil }
                return (metric, tonight, series.prior(tonight, since: since))
            }
            var nightZ: Double?
            var trend: (z: Double, status: String)?
            if let hrv = hrvCandidates.first(where: { $0.prior.count >= minimumBaselineDays }) ?? hrvCandidates.first {
                hasHeartSignal = true
                baselineNights = max(baselineNights, hrv.prior.count)
                let logs = hrv.prior.map { log($0.value) }
                vitals.append(reading(hrv.metric, hrv.tonight, prior: logs, floor: 0.15, logScale: true))
                if logs.count >= minimumBaselineDays {
                    let z = WellnessCalculator.deviation(log(hrv.tonight.value), from: logs, floor: 0.15)
                    nightZ = z
                    drivers.append((14 * z * 0.35, describe("Overnight HRV", z: z)))
                    // Seven-night mean against a reference that excludes the whole recent week.
                    let baselineLogs = hrv.prior.filter { $0.day < weekStart }.map { log($0.value) }
                    let recent = hrv.prior.filter { $0.day >= weekStart }.map(\.value) + [hrv.tonight.value]
                    if baselineLogs.count >= minimumBaselineDays, recent.count >= 3 {
                        let center = WellnessCalculator.median(baselineLogs)
                        let spread = max(0.10, 1.4826 * WellnessCalculator.median(baselineLogs.map { abs($0 - center) }))
                        let recentLogs = recent.map(log)
                        let meanLog = recentLogs.reduce(0, +) / Double(recentLogs.count)
                        let swc = 0.5 * spread
                        let status = meanLog < center - swc ? "below" : meanLog > center + swc ? "above" : "within"
                        let z = min(3, max(-3, (meanLog - center) / max(0.15, spread)))
                        trend = (z, status)
                        if status != "within" { drivers.append((15 * z * 0.15, "7-night HRV trend \(status) your baseline")) }
                    }
                }
            }

            var heartZ: Double?
            if let series = overnight[.heartRate], let tonight = series.byDay[date] {
                hasHeartSignal = true
                let prior = series.prior(tonight, since: since).map(\.value)
                baselineNights = max(baselineNights, prior.count)
                vitals.append(reading(.heartRate, tonight, prior: prior, floor: 3))
                if prior.count >= minimumBaselineDays {
                    let z = WellnessCalculator.deviation(tonight.value, from: prior, floor: 3)
                    heartZ = z
                    drivers.append((-14 * z * 0.25, describe("Sleeping heart rate", z: z)))
                }
            }

            var restingZ: Double?
            for spec in specs {
                guard let series = daily[spec.metric], let entry = series.byDay[date] else { continue }
                let prior = series.prior(entry, since: since).map(\.value)
                let vital = reading(spec.metric, entry, prior: prior, floor: spec.floor)
                vitals.append(vital)
                if spec.metric == .restingHeartRate {
                    baselineNights = max(baselineNights, prior.count)
                    hasHeartSignal = true
                    // Daily resting heart rate stands in only when no sleeping heart rate is calibrated.
                    if heartZ == nil, prior.count >= minimumBaselineDays {
                        let z = WellnessCalculator.deviation(entry.value, from: prior, floor: 3)
                        restingZ = z
                        drivers.append((-14 * z * 0.25, describe("Resting heart rate", z: z)))
                    }
                }
                if let label = spec.label {
                    if vital.isAboveRange { notes.append("\(label) above your range") }
                    if vital.isBelowRange { notes.append("\(label) below your range") }
                }
            }

            var score: Int?
            if let night = nights[date] {
                // The v4 morning readiness weights, renormalized over the signals this morning has.
                let hours = Double(night.minutes) / 60
                let continuity = min(1, hours / max(hours, night.end.timeIntervalSince(night.start) / 3600))
                let sleep = 80 * min(1, hours / goal) + 20 * continuity
                let shortfall = Int((goal * 60).rounded()) - night.minutes
                drivers.append(((sleep - 90) * 0.25, shortfall > 0
                    ? "Slept \(duration(night.minutes)) of \(duration(Int((goal * 60).rounded()))) goal"
                    : "Met \(duration(Int((goal * 60).rounded()))) sleep goal"))
                if night.interruptions >= 3 {
                    drivers.append(((continuity - 1) * 20 * 0.25 - 0.5, "\(night.interruptions) wake-ups overnight"))
                }
                let heart = heartZ ?? restingZ
                if nightZ != nil || heart != nil {
                    var weighted = sleep * 0.25
                    var weight = 0.25
                    if let trend {
                        weighted = sleep * 0.25 + WellnessCalculator.clamp(70 + 15 * trend.z) * 0.15
                        weight = 0.40
                    }
                    if let nightZ {
                        weighted += WellnessCalculator.clamp(72 + 14 * nightZ) * 0.35
                        weight += 0.35
                    }
                    if let heart {
                        weighted += WellnessCalculator.clamp(72 - 14 * heart) * 0.25
                        weight += 0.25
                    }
                    score = Int(WellnessCalculator.clamp(weighted / weight).rounded())
                    if nightZ == nil { notes.insert("Scored without overnight HRV", at: 0) }
                } else if hasHeartSignal {
                    notes.insert("Calibrating: \(baselineNights) of \(minimumBaselineDays) nights", at: 0)
                } else {
                    notes.insert("No overnight heart data", at: 0)
                }
            } else if !vitals.isEmpty {
                notes.insert("No main sleep recorded", at: 0)
            }

            let ranked = drivers.enumerated().sorted {
                abs($0.element.impact) != abs($1.element.impact) ? abs($0.element.impact) > abs($1.element.impact) : $0.offset < $1.offset
            }
            return RecoveryDay(date: date, score: score, factors: ranked.prefix(4).map(\.element.text) + notes,
                               vitals: vitals, baselineNights: baselineNights)
        }

        private func shifted(_ day: Date, by days: Int) -> Date {
            calendar.date(byAdding: .day, value: days, to: day).map(calendar.startOfDay) ?? day
        }

        private func reading(_ metric: HealthMetric, _ entry: Entry, prior: [Double], floor: Double,
                             logScale: Bool = false) -> VitalReading {
            var low: Double?
            var high: Double?
            if prior.count >= minimumBaselineDays {
                let center = WellnessCalculator.median(prior)
                let spread = max(floor, 1.4826 * WellnessCalculator.median(prior.map { abs($0 - center) }))
                low = max(0, logScale ? exp(center - rangeWidth * spread) : center - rangeWidth * spread)
                let upper = logScale ? exp(center + rangeWidth * spread) : center + rangeWidth * spread
                high = metric == .bloodOxygen ? min(1, upper) : upper
            }
            return VitalReading(metric: metric, value: entry.value, low: low, high: high,
                                source: entry.source, baselineDays: prior.count)
        }
    }

    private static func point(_ item: WellnessCalculator.Reading, now: Date) -> Point? {
        guard item.value.isFinite, item.value >= 0, item.date <= now, item.end >= item.date, item.end <= now else { return nil }
        var value = item.value
        // Broad input quality bounds, not thresholds for interpreting a person's health.
        let valid: Bool
        switch item.metric {
        case .heartRate, .restingHeartRate, .walkingHeartRate: valid = (20...250).contains(value)
        case .heartRateVariability, .heartRateVariabilityRMSSD: valid = (1...500).contains(value)
        case .bloodOxygen: valid = value > 0 && value <= 1
        case .respiratoryRate, .sleepingWristTemperature: valid = value > 0
        case .breathingDisturbances: valid = true
        case .vo2Max: valid = value > 0 && value <= 100
        case .heartRateRecovery: valid = value > 0 && value <= 150
        case .timeInDaylight: valid = value <= 1440
        case .mindfulMinutes:
            // Mindful sessions are category samples; their length is the amount.
            value = item.end.timeIntervalSince(item.date) / 60
            valid = value > 0 && value <= 1440
        default: return nil
        }
        return valid ? Point(date: item.date, value: value, source: item.source, motion: item.motion) : nil
    }

    /// Sources with more measured days rank first, so one device defines each day's value.
    private static func ranks(_ points: [Point], finder: inout DayFinder) -> [String: Int] {
        var days: [String: Set<Date>] = [:]
        for point in points { days[point.source, default: []].insert(finder.day(point.date)) }
        let ordered = days.map { (source: $0.key, days: $0.value.count) }.sorted {
            $0.days != $1.days ? $0.days > $1.days : $0.source < $1.source
        }
        return Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($0.element.source, $0.offset) })
    }

    private static func best(_ sources: [String: [Double]], rank: [String: Int]) -> (key: String, value: [Double])? {
        sources.min { (rank[$0.key] ?? .max, $0.key) < (rank[$1.key] ?? .max, $1.key) }
    }

    private static func overnight(_ points: [Point], nights: [Night], rank: [String: Int], minimum: Int) -> Series {
        var entries: [Entry] = []
        for night in nights {
            var index = lowerBound(points, night.start)
            var bySource: [String: [Double]] = [:]
            while index < points.count, points[index].date < night.end {
                let point = points[index]
                index += 1
                guard point.motion != "active", night.isAsleep(point.date) else { continue }
                bySource[point.source, default: []].append(point.value)
            }
            if let chosen = best(bySource.filter { $0.value.count >= minimum }, rank: rank) {
                entries.append(Entry(day: night.day, source: chosen.key, value: WellnessCalculator.median(chosen.value)))
            }
        }
        return Series(entries)
    }

    private static func daily(_ points: [Point], spec: Spec, rank: [String: Int], windows: [Span],
                              finder: inout DayFinder) -> Series {
        var inSleep: [Date: [String: [Double]]] = [:]
        var other: [Date: [String: [Double]]] = [:]
        var window = 0
        for point in points {
            // Points and windows are both sorted by start, so one cursor finds the enclosing night.
            while window + 1 < windows.count, windows[window + 1].start <= point.date { window += 1 }
            if window < windows.count, windows[window].start <= point.date, point.date <= windows[window].end {
                inSleep[finder.day(windows[window].end), default: [:]][point.source, default: []].append(point.value)
            } else {
                other[finder.day(point.date), default: [:]][point.source, default: []].append(point.value)
            }
        }
        // A day with values recorded during sleep ignores daytime spot checks of the same vital.
        let merged = other.merging(inSleep) { _, night in night }
        return Series(merged.compactMap { day, sources in
            best(sources, rank: rank).map { chosen in
                Entry(day: day, source: chosen.key,
                      value: spec.aggregate == .total ? chosen.value.reduce(0, +) : WellnessCalculator.median(chosen.value))
            }
        })
    }

    private static func lowerBound(_ points: [Point], _ target: Date) -> Int {
        var low = 0
        var high = points.count
        while low < high {
            let mid = (low + high) / 2
            if points[mid].date < target { low = mid + 1 } else { high = mid }
        }
        return low
    }

    private static func describe(_ name: String, z: Double) -> String {
        z >= 0.5 ? "\(name) above your usual" : z <= -0.5 ? "\(name) below your usual" : "\(name) near your usual"
    }

    private static func duration(_ minutes: Int) -> String {
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
    }
}
