import Foundation

struct WellnessEstimates: Codable, Equatable, Sendable {
    let algorithm: String
    let calculatedAt: String
    let stress: Score?
    let energy: Score?
    let state: String
    let baselineDays: Int
    let context: [String]
    let inputMetrics: [String]
    var readiness: Readiness? = nil
    var sleepRegularity: Double? = nil
    var sleepingHeartRate: Double? = nil
    var trainingLoad: TrainingLoad? = nil
    var vitals: VitalsSummary? = nil
    var autonomicBalance: AutonomicBalance? = nil

    struct Score: Codable, Equatable, Sendable {
        let value: Int
        let measuredAt: String
        let validUntil: String
        let confidence: String

        func isFresh(at date: Date) -> Bool {
            guard let expiry = try? Date(validUntil, strategy: .iso8601) else { return false }
            return expiry > date
        }
    }

    struct Readiness: Codable, Equatable, Sendable {
        let score: Int
        let status: String
        let hrv7dRollingMs: Double?
        let hrvBaselineMs: Double?
        let hrv7dCVPercent: Double?
        let nightsInWindow: Int
    }

    struct TrainingLoad: Codable, Equatable, Sendable {
        let todayTrimp: Double
        let acute7d: Double
        let chronic28d: Double
        let ratio: Double?
        let source: String
    }

    struct VitalsSummary: Codable, Equatable, Sendable {
        let status: String
        let outlierCount: Int
        let outliers: [String]
    }

    struct AutonomicBalance: Codable, Equatable, Sendable {
        let stressMinutes: Int
        let recoveryMinutes: Int
        let activeMinutes: Int
        let observedMinutes: Int
    }

    var slackText: String {
        let stressText = stress.map { "~\($0.value)" } ?? (state == "active" ? "Active" : "—")
        return "Stress \(stressText) · Energy \(energy.map { "~\($0.value)" } ?? "—") (est.)"
    }

    var expiresAt: Date? {
        [stress, energy].compactMap { $0 }.compactMap { try? Date($0.validUntil, strategy: .iso8601) }.min()
    }
}

enum WellnessCalculator {
    static let baselineWindowDays = 60
    static let lookbackDays = 61

    static let coreMetrics: Set<String> = Set([
        HealthMetric.sleepAnalysis, .heartRate, .restingHeartRate, .heartRateVariability,
        .heartRateVariabilityRMSSD, .steps, .activeEnergy, .exerciseMinutes, .workouts
    ].map(\.rawValue))

    static let usedMetrics: Set<HealthMetric> = [
        .sleepAnalysis, .heartRate, .restingHeartRate,
        .heartRateVariability, .heartRateVariabilityRMSSD,
        .bloodOxygen, .sleepingWristTemperature, .respiratoryRate,
        .breathingDisturbances,
        .steps, .activeEnergy, .exerciseMinutes, .workouts
    ]

    struct Reading: Sendable {
        let metric: HealthMetric
        let date: Date
        let end: Date
        let value: Double
        let source: String
        let motion: String?
        var activityType: UInt? = nil
    }

    private struct Sleep {
        let start: Date
        let end: Date
        let hours: Double
        var continuity: Double { min(1, hours / max(hours, end.timeIntervalSince(start) / 3600)) }
        var midpoint: Date { start.addingTimeInterval(end.timeIntervalSince(start) / 2) }
    }

    // Reuse local day and clock components across all the waking-day comparisons.
    // Each prior day contributes one median, regardless of sampling frequency.
    private struct Reference {
        struct Point {
            let minute: Int
            let value: Double
        }

        let byDay: [Date: [Point]]
        let calendar: Calendar

        init(_ samples: [Reading], calendar: Calendar) {
            self.calendar = calendar
            byDay = Dictionary(grouping: samples, by: { calendar.startOfDay(for: $0.date) }).mapValues { day in
                day.map {
                    let clock = calendar.dateComponents([.hour, .minute], from: $0.date)
                    return Point(minute: (clock.hour ?? 0) * 60 + (clock.minute ?? 0), value: $0.value)
                }
            }
        }

        func medians(before date: Date, matchingTime: Bool) -> [Double] {
            let today = calendar.startOfDay(for: date)
            guard let start = calendar.date(byAdding: .day, value: -baselineWindowDays, to: today) else { return [] }
            let minute = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
            return byDay.compactMap { day, points in
                guard day >= start, day < today else { return nil }
                let samples = points.compactMap { point -> Double? in
                    let difference = abs(minute - point.minute)
                    guard !matchingTime || min(difference, 1440 - difference) <= 180 else { return nil }
                    return point.value
                }
                return samples.isEmpty ? nil : median(samples)
            }
        }
    }

    static func calculate(_ samples: [SyncPayload.HealthSample], now: Date = .now,
                          calendar: Calendar = .current, sleepGoal: Double = 8) -> WellnessEstimates {
        report(samples, now: now, calendar: calendar, sleepGoal: sleepGoal).snapshot
    }

    static func report(_ samples: [SyncPayload.HealthSample], now: Date = .now,
                       calendar: Calendar = .current, sleepGoal: Double = 8) -> WellnessReport {
        let readings = samples.compactMap { sample -> Reading? in
            guard let metric = HealthMetric(rawValue: sample.type), let value = sample.value, value.isFinite,
                  value >= 0, let date = try? Date(sample.timestamp, strategy: .iso8601) else { return nil }
            let end = sample.endTimestamp.flatMap { try? Date($0, strategy: .iso8601) } ?? date
            return Reading(metric: metric, date: date, end: end, value: value,
                source: sample.metadata?["sourceBundleIdentifier"] ?? "unknown", motion: sample.metadata?["motionContext"])
        }
        return report(readings: readings, now: now, calendar: calendar, sleepGoal: sleepGoal)
    }

    static func calculate(readings rawReadings: [Reading], now: Date = .now,
                          calendar: Calendar = .current, sleepGoal: Double = 8) -> WellnessEstimates {
        report(readings: rawReadings, now: now, calendar: calendar, sleepGoal: sleepGoal).snapshot
    }

    static func report(readings rawReadings: [Reading], now: Date = .now,
                       calendar: Calendar = .current, sleepGoal: Double = 8) -> WellnessReport {
        let earliestAllowed = now.addingTimeInterval(-Double(lookbackDays) * 86_400)
        let readings = rawReadings.filter { item in
            guard usedMetrics.contains(item.metric), item.value.isFinite, item.value >= 0,
                  item.date <= now, item.date >= earliestAllowed,
                  item.end >= item.date, item.end <= now else { return false }
            // Broad input quality bounds, not thresholds for interpreting a person's health.
            switch item.metric {
            case .sleepAnalysis: return item.end > item.date && [1, 3, 4, 5].contains(item.value)
            case .heartRate, .restingHeartRate: return (20...250).contains(item.value)
            case .heartRateVariability, .heartRateVariabilityRMSSD: return (1...500).contains(item.value)
            case .bloodOxygen: return item.value > 0 && item.value <= 1
            case .respiratoryRate, .sleepingWristTemperature: return item.value > 0
            default: break
            }
            return true
        }
        let grouped = Dictionary(grouping: readings, by: \.metric).mapValues { items in
            let sources = Dictionary(grouping: items, by: \.source)
            // Prefer a usable current source over a retired device with more history.
            // Workouts are exclusion intervals, so every source can veto a resting score.
            if items.first?.metric == .workouts { return items.sorted { $0.date < $1.date } }
            let ranked = sources.map { source, samples in
                let days = Set(samples.map { calendar.startOfDay(for: $0.date) }).count
                let age = now.timeIntervalSince(samples.map(\.end).max() ?? .distantPast)
                let cardiac = [.heartRate, .heartRateVariability, .heartRateVariabilityRMSSD].contains(samples[0].metric)
                let window: TimeInterval = cardiac ? 5400 : 129600
                let current = age < window && days >= 8
                return (name: source, days: days, current: current)
            }
            let selected = ranked.max {
                if $0.current != $1.current { return $1.current }
                if $0.days != $1.days { return $0.days < $1.days }
                return $0.name > $1.name
            }
            return (selected.flatMap { sources[$0.name] } ?? []).sorted {
                if $0.date != $1.date { return $0.date < $1.date }
                if $0.end != $1.end { return $0.end < $1.end }
                if $0.value != $1.value { return $0.value < $1.value }
                return ($0.motion ?? "") < ($1.motion ?? "")
            }
        }
        let maxDurations = grouped.mapValues { items in
            items.reduce(0.0) { max($0, $1.end.timeIntervalSince($1.date)) }
        }
        func values(_ metric: HealthMetric) -> [Reading] { grouped[metric] ?? [] }
        func lowerBound(_ items: [Reading], _ target: Date) -> Int {
            var low = 0
            var high = items.count
            while low < high {
                let mid = (low + high) / 2
                if items[mid].date < target { low = mid + 1 }
                else { high = mid }
            }
            return low
        }
        let workouts = values(.workouts)
        func inWorkoutRecovery(_ date: Date) -> Bool {
            workouts.contains { $0.date <= date && $0.end.addingTimeInterval(30 * 60) >= date }
        }
        func inWorkout(_ date: Date) -> Bool {
            workouts.contains { $0.date <= date && $0.end >= date }
        }
        let heartRates = values(.heartRate)
        let sleepSamples = values(.sleepAnalysis)
        let sleeps = sleepEpisodes(sleepSamples)
        let mainSleeps = sleeps.filter { $0.hours >= 3 }
        func asleep(_ date: Date) -> Bool {
            let i = lowerBound(sleepSamples, date.addingTimeInterval(-(maxDurations[.sleepAnalysis] ?? 0)))
            for item in sleepSamples[i...] {
                if item.date > date { break }
                if item.end > date { return true }
            }
            return false
        }
        let activeHeartRates = heartRates.filter { $0.motion == "active" }

        func dailyBaseline(_ metric: HealthMetric, at date: Date) -> [Double] {
            Reference(values(metric), calendar: calendar).medians(before: date, matchingTime: false)
        }

        func load(_ metric: HealthMetric, from start: Date, to end: Date) -> Double {
            let items = values(metric)
            guard !items.isEmpty else { return 0 }
            let searchStart = start.addingTimeInterval(-(maxDurations[metric] ?? 0))
            var index = lowerBound(items, searchStart)
            var total = 0.0
            while index < items.count {
                let item = items[index]
                index += 1
                if item.date >= end { break }
                let duration = item.end.timeIntervalSince(item.date)
                if duration > 0 {
                    let overlap = max(0, min(item.end, end).timeIntervalSince(max(item.date, start)))
                    if overlap > 0 { total += item.value * min(1, overlap / duration) }
                } else if item.date >= start {
                    total += item.value
                }
            }
            return total
        }

        func hasActiveHeartRate(near date: Date) -> Bool {
            guard !activeHeartRates.isEmpty else { return false }
            let start = date.addingTimeInterval(-5 * 60)
            let end = date.addingTimeInterval(5 * 60)
            var index = lowerBound(activeHeartRates, start)
            while index < activeHeartRates.count {
                let item = activeHeartRates[index]
                if item.date >= end { break }
                if abs(item.date.timeIntervalSince(date)) < 5 * 60 { return true }
                index += 1
            }
            return false
        }

        func isActive(at date: Date) -> Bool {
            inWorkoutRecovery(date)
                || load(.steps, from: date.addingTimeInterval(-15 * 60), to: date) > 150
                || load(.exerciseMinutes, from: date.addingTimeInterval(-15 * 60), to: date) >= 5
                || hasActiveHeartRate(near: date)
        }

        let methods: [HealthMetric] = [.heartRateVariabilityRMSSD, .heartRateVariability]
        var quiet: [HealthMetric: [Reading]] = [:]
        for metric in methods + [.heartRate] {
            quiet[metric] = values(metric).filter {
                $0.motion != "active" && !asleep($0.date) && !isActive(at: $0.date)
            }
        }
        var references: [HealthMetric: Reference] = [:]
        func restingBaseline(_ metric: HealthMetric, at date: Date) -> [Double] {
            if references[metric] == nil { references[metric] = Reference(quiet[metric] ?? [], calendar: calendar) }
            return references[metric]?.medians(before: date, matchingTime: true) ?? []
        }
        let inactiveHeartRates = quiet[.heartRate] ?? []
        struct Observation {
            let value: Double
            let date: Date
            let confidence: String
            let evidence: WellnessReport.StressEvidence
            let days: Int
        }
        var stressDays = 0
        func stress(at date: Date, since start: Date? = nil) -> Observation? {
            guard !isActive(at: date), !asleep(date) else { return nil }
            let cutoff = max(start ?? .distantPast, date.addingTimeInterval(-90 * 60))
            var best: Observation?
            for metric in methods {
                let items = quiet[metric] ?? []
                let index = lowerBound(items, cutoff)
                let recent = items[index...].prefix { $0.date <= date }.filter { item in
                    date.timeIntervalSince(item.date) < 90 * 60 &&
                        !sleeps.contains { $0.end > item.date && $0.start <= date } &&
                        !workouts.contains { $0.end > item.date && $0.date <= date }
                }
                guard let latest = recent.last else { continue }
                let reference = restingBaseline(metric, at: latest.date)
                if start == nil { stressDays = max(stressDays, reference.count) }
                guard reference.count >= 7 else { continue }
                if let best, latest.date <= best.date { continue }

                // Give repeated uploads in the same five minutes a single vote.
                let clusters = Dictionary(grouping: recent) { Int($0.date.timeIntervalSince1970 / 300) }
                let logValues = clusters.keys.sorted().suffix(3).map { key in
                    median((clusters[key] ?? []).map { log($0.value) })
                }
                let smoothed = median(logValues)
                let hrv = -deviation(smoothed, from: reference.map(log), floor: 0.15)
                let hrStart = latest.date.addingTimeInterval(-10 * 60)
                let hrEnd = min(date, latest.date.addingTimeInterval(10 * 60))
                let nearby = inactiveHeartRates[lowerBound(inactiveHeartRates, hrStart)...].prefix { $0.date <= hrEnd }
                let hrReference = nearby.isEmpty ? [] : restingBaseline(.heartRate, at: latest.date)
                let corroborated = hrReference.count >= 7
                let heart = corroborated ? median(nearby.map(\.value)) : nil
                let hrZ = heart.map { deviation($0, from: hrReference, floor: 5) }
                let conflict = hrZ.map { abs(hrv - $0) >= 2 && hrv * $0 < 0 } ?? false
                // Shrink isolated or conflicting evidence toward the personal midpoint.
                let reliability = conflict ? 0.5 : corroborated || logValues.count > 1 ? 1.0 : 0.65
                let activation = hrZ.map { 0.7 * hrv + 0.3 * $0 } ?? hrv
                let knownRest = nearby.contains { $0.motion == "sedentary" }
                let strong = knownRest && reference.count >= 14 && logValues.count >= 2
                let stale = date.timeIntervalSince(latest.date) >= 60 * 60
                let confidence = conflict || stale || !corroborated ? "low" : strong ? "high" : "medium"
                let evidence = WellnessReport.StressEvidence(
                    method: metric == .heartRateVariabilityRMSSD ? "RMSSD" : "SDNN",
                    recentMS: round1(exp(smoothed)), typicalMS: round1(median(reference)),
                    sampleCount: logValues.count, heartRate: heart.map(round1),
                    typicalHeartRate: corroborated ? round1(median(hrReference)) : nil, conflicting: conflict)
                best = Observation(value: clamp(30 + 20 * reliability * activation), date: latest.date,
                                   confidence: confidence, evidence: evidence, days: reference.count)
            }
            return best
        }

        func overnightHR(for sleep: Sleep) -> Double? {
            let startIdx = lowerBound(heartRates, sleep.start)
            var samples: [Double] = []
            var idx = startIdx
            while idx < heartRates.count {
                let item = heartRates[idx]
                idx += 1
                if item.date >= sleep.end { break }
                if asleep(item.date), item.motion != "active" { samples.append(item.value) }
            }
            return samples.count >= 3 ? median(samples) : nil
        }

        func overnightHRV(_ metric: HealthMetric, for sleep: Sleep) -> Double? {
            let items = values(metric)
            var idx = lowerBound(items, sleep.start)
            var vals: [Double] = []
            while idx < items.count {
                let item = items[idx]
                idx += 1
                if item.date >= sleep.end { break }
                if asleep(item.date), item.motion != "active" { vals.append(item.value) }
            }
            return vals.isEmpty ? nil : median(vals)
        }

        // Banister TRIMP (cardiovascular strain from heart rate reserve)
        let nightlyHRValues = mainSleeps.compactMap { overnightHR(for: $0) }
        let restingHRRef: Double = {
            if !nightlyHRValues.isEmpty { return median(nightlyHRValues) }
            let rhr = values(.restingHeartRate).map(\.value).filter { $0 > 0 }
            if !rhr.isEmpty { return median(rhr) }
            return 60
        }()
        let positiveHRValues = heartRates.map(\.value).filter { $0 > 0 }.sorted()
        let observedMaxHR = positiveHRValues.isEmpty ? 185.0 : positiveHRValues[min(positiveHRValues.count - 1, Int(Double(positiveHRValues.count - 1) * 0.99))]
        let hrMax = max(165.0, max(observedMaxHR, restingHRRef + 60.0))

        // Require evidence of exertion. A high seated HR must not also debit exercise.
        let todayStart = calendar.startOfDay(for: now)
        let wake = mainSleeps.last.flatMap { now.timeIntervalSince($0.end) < 30 * 3600 ? $0.end : nil }
        var dailyTrimpByDay: [Date: Double] = [:]
        var awakeTrimp = 0.0
        for (previous, current) in zip(heartRates, heartRates.dropFirst()) {
            let dt = current.date.timeIntervalSince(previous.date)
            guard dt > 0, dt <= 600,
                  (previous.motion == "active" && current.motion == "active") ||
                  (inWorkout(previous.date) && inWorkout(current.date)) else { continue }
            let mean = (previous.value + current.value) / 2
            let reserve = min(1, (mean - restingHRRef) / (hrMax - restingHRRef))
            guard reserve > 0.05 else { continue }
            let strain = min(dt, 300) / 60 * reserve * 0.64 * exp(1.92 * reserve)
            dailyTrimpByDay[calendar.startOfDay(for: current.date), default: 0] += strain
            if let wake, previous.date >= wake { awakeTrimp += strain }
        }

        func ewmaTrainingLoad() -> WellnessEstimates.TrainingLoad? {
            let candidates: [(String, [Date: Double])] = [
                ("trimp", dailyTrimpByDay),
                ("activeEnergy", Dictionary(grouping: values(.activeEnergy), by: { calendar.startOfDay(for: $0.date) }).mapValues { $0.reduce(0) { $0 + $1.value } }),
                ("exercise", Dictionary(grouping: values(.exerciseMinutes), by: { calendar.startOfDay(for: $0.date) }).mapValues { $0.reduce(0) { $0 + $1.value } }),
                ("steps", Dictionary(grouping: values(.steps), by: { calendar.startOfDay(for: $0.date) }).mapValues { $0.reduce(0) { $0 + $1.value } })
            ]
            for (sourceName, byDay) in candidates {
                let start = calendar.date(byAdding: .day, value: -27, to: todayStart) ?? todayStart
                let activeDays = byDay.filter { $0.key >= start && $0.key < todayStart && $0.value > 0 }.count
                guard activeDays >= 7 else { continue }
                let lambdaAcute = 2.0 / 8.0
                let lambdaChronic = 2.0 / 29.0
                var acute = 0.0
                var chronic = 0.0
                var initialized = false
                for offset in stride(from: 27, through: 0, by: -1) {
                    guard let day = calendar.date(byAdding: .day, value: -offset, to: todayStart) else { continue }
                    let dayLoad = byDay[day] ?? 0
                    if !initialized {
                        acute = dayLoad
                        chronic = dayLoad
                        initialized = true
                    } else {
                        acute = dayLoad * lambdaAcute + (1.0 - lambdaAcute) * acute
                        chronic = dayLoad * lambdaChronic + (1.0 - lambdaChronic) * chronic
                    }
                }
                let ratio = chronic > 0.001 ? round1(acute / chronic) : nil
                return WellnessEstimates.TrainingLoad(
                    todayTrimp: round1(wake == nil ? dailyTrimpByDay[todayStart] ?? 0 : awakeTrimp),
                    acute7d: round1(acute),
                    chronic28d: round1(chronic),
                    ratio: ratio,
                    source: sourceName
                )
            }
            return nil
        }

        // Compare complete local days only. Missing days break a pair and the current
        // afternoon must not count as a known awake evening. Sample actual asleep stages.
        func computeSleepRegularity() -> Double? {
            guard !mainSleeps.isEmpty else { return nil }
            var previous: [Bool]?
            var pairs = 0
            var matches = 0
            for offset in -14 ... -1 {
                guard let day = calendar.date(byAdding: .day, value: offset, to: todayStart),
                      let end = calendar.date(byAdding: .day, value: 1, to: day),
                      end.timeIntervalSince(day) == 86_400,
                      mainSleeps.contains(where: { $0.start < end && $0.end > day }) else {
                    previous = nil
                    continue
                }
                let grid = (0..<96).map { asleep(day.addingTimeInterval(Double($0 * 900 + 450))) }
                if let previous {
                    pairs += 96
                    matches += zip(previous, grid).filter { $0 == $1 }.count
                }
                previous = grid
            }
            guard pairs >= 5 * 96 else { return nil }
            return round1(clamp(-100 + 200 * Double(matches) / Double(pairs)))
        }

        let active = isActive(at: now)
        let currentStress = stress(at: now)
        if let currentStress { stressDays = currentStress.days }
        var baselineDays = stressDays
        var sleepDays = 0
        var budget: WellnessReport.EnergyBudget?
        var intervals: [WellnessReport.Interval] = []
        var context: [String] = []
        var stressScore = currentStress.map {
            WellnessEstimates.Score(value: Int($0.value.rounded()), measuredAt: $0.date.ISO8601Format(),
                validUntil: $0.date.addingTimeInterval(90 * 60).ISO8601Format(), confidence: $0.confidence)
        }
        if active { context.append("Recent activity; stress is withheld during exertion and workout recovery.") }

        if currentStress?.evidence.conflicting == true {
            context.append("Heart rate and HRV point in different directions. Stress confidence is low.")
        }

        var comparedVitals = 0
        var vitalOutliers: [String] = []
        var extremeVitalShift = false
        for metric in [HealthMetric.sleepingWristTemperature, .respiratoryRate, .bloodOxygen, .breathingDisturbances] {
            guard let latest = values(metric).last, now.timeIntervalSince(latest.date) < 36 * 3600 else { continue }
            let reference = dailyBaseline(metric, at: latest.date)
            guard reference.count >= 7 else { continue }
            comparedVitals += 1
            let floor: Double = switch metric {
            case .bloodOxygen: 0.01
            case .sleepingWristTemperature: 0.2
            case .breathingDisturbances: 2.0
            default: 1.0
            }
            let z = deviation(latest.value, from: reference, floor: floor)
            let isUnfavorable = metric == .bloodOxygen ? z <= -1.5 : z >= 1.5
            if isUnfavorable {
                vitalOutliers.append(metric.rawValue)
            }
            if metric != .breathingDisturbances && abs(z) >= 3 {
                extremeVitalShift = true
                context.append("\(metric.rawValue) differs from your baseline; interpretation is less certain.")
            }
        }

        // Latest main sleep, overnight HR/HRV, 7d rolling HRV vs 60d SWC, and energy/readiness
        let sleepRegularity = computeSleepRegularity()
        let trainingLoad = ewmaTrainingLoad()
        var sleepingHeartRateValue: Double?
        var readinessValue: WellnessEstimates.Readiness?
        var energyScore: WellnessEstimates.Score?
        var autonomicBalanceValue: WellnessEstimates.AutonomicBalance?

        if let sleep = mainSleeps.last, now.timeIntervalSince(sleep.end) < 30 * 3600 {
            let wakeDay = calendar.startOfDay(for: sleep.end)
            let priorDays = Dictionary(grouping: mainSleeps.filter { $0.end < wakeDay && $0.end < sleep.start }) {
                calendar.startOfDay(for: $0.end)
            }
            let previous = priorDays.values.compactMap { $0.max { $0.hours < $1.hours } }
                .sorted { $0.end < $1.end }.suffix(baselineWindowDays)
            sleepDays = previous.count
            baselineDays = max(baselineDays, sleepDays)

            // Overnight sleeping HR + baseline check
            let lastNightHR = overnightHR(for: sleep)
            if let lastNightHR {
                sleepingHeartRateValue = round1(lastNightHR)
            }
            let priorNightHRs = previous.compactMap { overnightHR(for: $0) }
            var overnightHRZ: Double?
            if let lastNightHR, priorNightHRs.count >= 7 {
                let z = deviation(lastNightHR, from: priorNightHRs, floor: 3)
                comparedVitals += 1
                overnightHRZ = z
                if z >= 1.5 { vitalOutliers.append("Overnight Heart Rate") }
            }

            // Overnight HRV + 7-day rolling ln(HRV) vs 60-day SWC (Plews / Buchheit / Altini)
            var overnightHRVZ: Double?
            for metric in [HealthMetric.heartRateVariabilityRMSSD, .heartRateVariability] {
                let priorNightHRVs = previous.compactMap { s -> (end: Date, value: Double)? in
                    guard let v = overnightHRV(metric, for: s) else { return nil }
                    return (s.end, v)
                }
                let lastNightHRV = overnightHRV(metric, for: sleep)
                let weekStart = calendar.date(byAdding: .day, value: -6, to: wakeDay) ?? wakeDay
                let recent7dEntries = (priorNightHRVs + (lastNightHRV.map { [(sleep.end, $0)] } ?? []))
                    .filter { $0.end >= weekStart }
                let allRecent7d = recent7dEntries.map(\.value)
                guard let lastNightHRV, priorNightHRVs.count >= 7 else { continue }
                // Overnight recovery can calibrate after seven nights. The multi-night trend
                // needs a separate reference window that excludes the entire recent week.
                let nightZ = deviation(log(lastNightHRV), from: priorNightHRVs.map { log($0.value) }, floor: 0.15)
                if overnightHRVZ == nil {
                    comparedVitals += 1
                    overnightHRVZ = nightZ
                    if nightZ <= -1.5 { vitalOutliers.append("Overnight HRV") }
                }
                let baselineLogs = priorNightHRVs.filter { $0.end < weekStart }.map { log($0.value) }
                guard baselineLogs.count >= 7 else { continue }
                let centerLog = median(baselineLogs)
                let spreadLog = max(0.10, 1.4826 * median(baselineLogs.map { abs($0 - centerLog) }))
                if allRecent7d.count >= 3 {
                    let recentLogs = allRecent7d.map(log)
                    let meanLog = recentLogs.reduce(0, +) / Double(recentLogs.count)
                    let variance = recentLogs.reduce(0) { $0 + pow($1 - meanLog, 2) } / Double(max(1, recentLogs.count - 1))
                    let cvPercent = (sqrt(variance) / max(0.01, meanLog)) * 100.0
                    let swc = 0.5 * spreadLog
                    let status = meanLog < centerLog - swc ? "suppressed" : meanLog > centerLog + swc ? "elevated" : "normal"
                    let trendZ = min(3, max(-3, (meanLog - centerLog) / max(0.15, spreadLog)))
                    // Compute morning readiness score (0...100)
                    let goal = min(10, max(6, sleepGoal.isFinite ? sleepGoal : 8))
                    let sleepComp = 80 * min(1, sleep.hours / goal) + 20 * sleep.continuity
                    var rWeighted = sleepComp * 0.25 + clamp(70 + 15 * trendZ) * 0.15
                    var rWeight = 0.40
                    rWeighted += clamp(72 + 14 * nightZ) * 0.35
                    rWeight += 0.35
                    if let hrZ = overnightHRZ {
                        rWeighted += clamp(72 - 14 * hrZ) * 0.25
                        rWeight += 0.25
                    }
                    readinessValue = WellnessEstimates.Readiness(
                        score: Int(clamp(rWeighted / rWeight).rounded()),
                        status: status,
                        hrv7dRollingMs: round1(exp(meanLog)),
                        hrvBaselineMs: round1(exp(centerLog)),
                        hrv7dCVPercent: cvPercent <= 100 ? round1(cvPercent) : nil,
                        nightsInWindow: allRecent7d.count
                    )
                    break
                }
            }

            if vitalOutliers.count >= 2 {
                context.append("Multiple vitals shifted from baseline (\(vitalOutliers.prefix(3).joined(separator: ", "))). Confidence is lower.")
            }

            if sleepDays >= 7 {
                let goal = min(10, max(6, sleepGoal.isFinite ? sleepGoal : 8))
                let sleepQuality: Double
                if let sri = sleepRegularity {
                    sleepQuality = 75 * min(1, sleep.hours / goal) + 15 * sleep.continuity + 10 * (sri / 100.0)
                } else {
                    sleepQuality = 80 * min(1, sleep.hours / goal) + 20 * sleep.continuity
                }
                var weighted = sleepQuality * 0.6
                var weight = 0.6
                var recoverySignals = 0

                if let hrvZ = overnightHRVZ {
                    weighted += clamp(75 + 12 * hrvZ) * 0.25
                    weight += 0.25
                    recoverySignals += 1
                }

                if let hrZ = overnightHRZ {
                    weighted += clamp(75 - 12 * hrZ) * 0.15
                    weight += 0.15
                    recoverySignals += 1
                } else {
                    let overnight = values(.restingHeartRate).filter { $0.date >= sleep.start && $0.date <= sleep.end.addingTimeInterval(3600) && $0.value > 0 }
                    let reference = dailyBaseline(.restingHeartRate, at: sleep.start)
                    if !overnight.isEmpty, reference.count >= 7 {
                        let z = -deviation(median(overnight.map(\.value)), from: reference, floor: 3)
                        weighted += clamp(75 + 12 * z) * 0.15
                        weight += 0.15
                        recoverySignals += 1
                    }
                }

                // Exponentially decayed 10-day sleep debt (tau = 4 days)
                let debtStart = calendar.date(byAdding: .day, value: -9, to: wakeDay) ?? wakeDay
                let recentSleeps = previous.filter { $0.end >= debtStart } + [sleep]
                var debtWeightedSum = 0.0
                var debtWeightTotal = 0.0
                for entry in recentSleeps {
                    let daysAgo = max(0.0, sleep.end.timeIntervalSince(entry.end) / 86_400)
                    let w = exp(-daysAgo / 4.0)
                    debtWeightedSum += w * max(0.0, goal - entry.hours)
                    debtWeightTotal += w
                }
                let debt = debtWeightTotal > 0 ? debtWeightedSum / debtWeightTotal : 0

                let awakeHours = max(0, now.timeIntervalSince(sleep.end) / 3600)

                // Physical load: prioritize Banister TRIMP (validated HR) over noisy activeEnergy
                var activityDrain = 0.0
                let priorTrimpDays = dailyTrimpByDay.filter { $0.key < calendar.startOfDay(for: sleep.start) && $0.value > 0 }.map(\.value)
                var activitySource: String?
                if awakeTrimp > 0, priorTrimpDays.count >= 7, median(priorTrimpDays) > 0 {
                    activityDrain = min(30, 20 * awakeTrimp / median(priorTrimpDays))
                    activitySource = "Workout heart rate"
                } else {
                    for metric in [HealthMetric.activeEnergy, .exerciseMinutes, .steps] {
                        let daily = Dictionary(grouping: values(metric).filter { $0.date < sleep.start }, by: { calendar.startOfDay(for: $0.date) }).values.map { $0.reduce(0) { $0 + $1.value } }
                        let amount = load(metric, from: sleep.end, to: now)
                        if amount > 0, daily.count >= 7, median(daily) > 0 {
                            activitySource = metric.rawValue
                            activityDrain = min(30, 20 * amount / median(daily))
                            break
                        }
                    }
                }

                // Non-overlapping completed quarters. Never carry a sample into an empty period.
                var stressDrain = 0.0
                var restRecharge = 0.0
                var start = sleep.end
                while start.addingTimeInterval(900) <= now {
                    let end = start.addingTimeInterval(900)
                    let last = Date(timeIntervalSinceReferenceDate: end.timeIntervalSinceReferenceDate.nextDown)
                    let interval: WellnessReport.Interval
                    if asleep(start.addingTimeInterval(450)) {
                        interval = .asleep
                    } else if isActive(at: last) || workouts.contains(where: { $0.date < end && $0.end > start })
                        || activeHeartRates.dropFirst(lowerBound(activeHeartRates, start)).first.map({ $0.date < end }) == true {
                        interval = .active
                    } else if let observation = stress(at: last, since: start) {
                        let weight = observation.confidence == "low" ? 0.5 : 1.0
                        stressDrain += max(0, observation.value - 30) / 70 * 1.5 * weight
                        restRecharge += observation.value <= 25 ? 0.25 * weight : 0
                        interval = observation.value >= 55 ? .elevated : observation.value <= 25 ? .restful : .typical
                    } else {
                        interval = .unknown
                    }
                    intervals.append(interval)
                    start = end
                }
                let covered = intervals.filter(\.observed).count
                let activeCount = intervals.filter { $0 == .active }.count
                if covered > 0 || activeCount > 0 {
                    autonomicBalanceValue = .init(
                        stressMinutes: intervals.filter { $0 == .elevated }.count * 15,
                        recoveryMinutes: intervals.filter { $0 == .restful }.count * 15,
                        activeMinutes: activeCount * 15, observedMinutes: covered * 15)
                }

                // Borbely Two-Process Sleep Model: Process S (saturating homeostatic pressure) + Process C (circadian rhythm)
                let homeostaticLoad = 52.0 * (1.0 - exp(-awakeHours / 18.2))
                let midpointHours: [Double] = previous.suffix(14).map { s in
                    let comps = calendar.dateComponents([.hour, .minute], from: s.midpoint)
                    return Double(comps.hour ?? 3) + Double(comps.minute ?? 0) / 60.0
                }
                let habitualMidpoint = circularMeanHour(midpointHours) ?? 3.0
                let nowComps = calendar.dateComponents([.hour, .minute], from: now)
                let nowHour = Double(nowComps.hour ?? 12) + Double(nowComps.minute ?? 0) / 60.0
                var hoursSinceMidpoint = (nowHour - habitualMidpoint).truncatingRemainder(dividingBy: 24.0)
                if hoursSinceMidpoint < 0 { hoursSinceMidpoint += 24.0 }
                let circadianWave = -0.55 * cos(2.0 * .pi * hoursSinceMidpoint / 24.0)
                    + 0.35 * cos(4.0 * .pi * (hoursSinceMidpoint - 5.0) / 24.0)
                let circadianAdjustment = 3.0 * circadianWave

                let naps = sleeps.filter { $0.start > sleep.end && $0.hours < 3 }.reduce(0) { $0 + $1.hours }
                let morningReserve = clamp(weighted / weight - debt * 4)
                let accumulatedLoad = homeostaticLoad + activityDrain + stressDrain
                let remaining = morningReserve > 0 ? morningReserve * exp(-accumulatedLoad / morningReserve) : 0
                let timed = clamp(remaining + circadianAdjustment)
                let value = clamp(timed + min(10, naps * 8) + min(5, restRecharge))
                // Allocate the exponential loss proportionally. Round cumulative totals so rows reconcile.
                let cost = accumulatedLoad > 0 ? (morningReserve - remaining) / accumulatedLoad : 0
                let morning = Int(morningReserve.rounded())
                let afterTime = Int((morningReserve - homeostaticLoad * cost).rounded())
                let afterActivity = Int((remaining + stressDrain * cost).rounded())
                let net = Int(remaining.rounded())
                let afterTiming = Int(timed.rounded())

                let freshSignal = [HealthMetric.heartRate, .heartRateVariability, .heartRateVariabilityRMSSD]
                    .compactMap { values($0).last(where: { $0.value > 0 && now.timeIntervalSince($0.date) < 90 * 60 })?.date }
                    .max()
                let hasConfidencePenalty = extremeVitalShift || vitalOutliers.count >= 2 || active
                if let freshSignal {
                    budget = .init(sleepMinutes: Int((sleep.hours * 60).rounded()), goalMinutes: Int(goal * 60),
                        shortfallMinutes: Int((debt * 60).rounded()), morning: morning,
                        awakeCost: morning - afterTime, activityCost: afterTime - afterActivity,
                        stressCost: afterActivity - net, timing: afterTiming - net,
                        rest: Int(value.rounded()) - afterTiming, activitySource: activitySource)
                    let coverage = Double(covered) / Double(max(1, intervals.count))
                    let high = recoverySignals >= 2 && sleepDays >= 14 && covered >= 4 && coverage >= 0.5
                    let medium = recoverySignals > 0 && coverage >= 0.25
                    let confidence = high ? "high" : medium ? "medium" : "low"
                    energyScore = .init(value: Int(value.rounded()), measuredAt: freshSignal.ISO8601Format(),
                        validUntil: freshSignal.addingTimeInterval(90 * 60).ISO8601Format(), confidence: hasConfidencePenalty ? "low" : confidence)
                }
                if Double(covered) / max(1, awakeHours * 4) < 0.25 { context.append("Sparse daytime HRV; energy uses sleep, circadian timing and available activity.") }
            }
        }

        if (extremeVitalShift || vitalOutliers.count >= 2 || active), let score = stressScore {
            stressScore = .init(value: score.value, measuredAt: score.measuredAt, validUntil: score.validUntil, confidence: "low")
        }

        let vitalsSummary: WellnessEstimates.VitalsSummary? = comparedVitals > 0 ? WellnessEstimates.VitalsSummary(
            status: vitalOutliers.count >= 2 ? "elevated" : vitalOutliers.count == 1 ? "mild" : "normal",
            outlierCount: vitalOutliers.count,
            outliers: vitalOutliers
        ) : nil

        baselineDays = min(baselineWindowDays, baselineDays)
        let state = active ? "active" : stressScore != nil || energyScore != nil ? "ready" : baselineDays < 7 ? "calibrating" : "unavailable"
        if energyScore == nil { context.append("Energy needs a recent main sleep, seven prior sleep days and a recent heart signal.") }
        if stressScore == nil && !active { context.append("Stress needs recent HRV and seven prior days at a similar time.") }

        let snapshot = WellnessEstimates(
            algorithm: "pulsewire-wellness-v4",
            calculatedAt: now.ISO8601Format(),
            stress: stressScore,
            energy: energyScore,
            state: state,
            baselineDays: baselineDays,
            context: context,
            inputMetrics: grouped.keys.map(\.rawValue).sorted(),
            readiness: readinessValue,
            sleepRegularity: sleepRegularity,
            sleepingHeartRate: sleepingHeartRateValue,
            trainingLoad: trainingLoad,
            vitals: vitalsSummary,
            autonomicBalance: autonomicBalanceValue
        )
        return WellnessReport(snapshot: snapshot, stressDays: stressDays, sleepDays: sleepDays,
                              evidence: currentStress?.evidence, energy: budget, wake: wake, intervals: intervals)
    }

    private static func sleepEpisodes(_ readings: [Reading]) -> [Sleep] {
        var result: [Sleep] = []
        var start: Date?
        var end: Date?
        var hours = 0.0
        for item in readings where item.end > item.date {
            if let previousEnd = end, item.date.timeIntervalSince(previousEnd) > 90 * 60, let previousStart = start {
                result.append(Sleep(start: previousStart, end: previousEnd, hours: hours))
                start = nil
                end = nil
                hours = 0
            }
            if start == nil { start = item.date }
            hours += max(0, item.end.timeIntervalSince(max(item.date, end ?? item.date))) / 3600
            end = max(end ?? item.end, item.end)
        }
        if let start, let end { result.append(Sleep(start: start, end: end, hours: hours)) }
        return result
    }

    private static func circularMeanHour(_ hours: [Double]) -> Double? {
        guard !hours.isEmpty else { return nil }
        var sinSum = 0.0
        var cosSum = 0.0
        for h in hours {
            let angle = 2.0 * .pi * h / 24.0
            sinSum += sin(angle)
            cosSum += cos(angle)
        }
        var angle = atan2(sinSum, cosSum)
        if angle < 0 { angle += 2.0 * .pi }
        return angle * 24.0 / (2.0 * .pi)
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    static func deviation(_ value: Double, from baseline: [Double], floor: Double) -> Double {
        let center = median(baseline)
        let spread = max(floor, 1.4826 * median(baseline.map { abs($0 - center) }))
        return min(3, max(-3, (value - center) / spread))
    }

    static func clamp(_ value: Double) -> Double { min(100, max(0, value)) }
    private static func round1(_ value: Double) -> Double { (value * 10).rounded() / 10 }
}
