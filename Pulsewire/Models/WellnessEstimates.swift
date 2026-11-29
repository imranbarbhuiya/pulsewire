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
    }

    private struct Sleep {
        let start: Date
        let end: Date
        let hours: Double
        var continuity: Double { min(1, hours / max(hours, end.timeIntervalSince(start) / 3600)) }
        var midpoint: Date { start.addingTimeInterval(end.timeIntervalSince(start) / 2) }
    }

    private struct BaselineKey: Hashable {
        let metric: HealthMetric
        let date: Date
        let matchingTime: Bool
    }

    static func calculate(_ samples: [SyncPayload.HealthSample], now: Date = .now,
                          calendar: Calendar = .current, sleepGoal: Double = 8) -> WellnessEstimates {
        let readings = samples.compactMap { sample -> Reading? in
            guard let metric = HealthMetric(rawValue: sample.type), let value = sample.value, value.isFinite,
                  value >= 0, let date = try? Date(sample.timestamp, strategy: .iso8601) else { return nil }
            let end = sample.endTimestamp.flatMap { try? Date($0, strategy: .iso8601) } ?? date
            return Reading(metric: metric, date: date, end: end, value: value,
                source: sample.metadata?["sourceBundleIdentifier"] ?? "unknown", motion: sample.metadata?["motionContext"])
        }
        return calculate(readings: readings, now: now, calendar: calendar, sleepGoal: sleepGoal)
    }

    static func calculate(readings rawReadings: [Reading], now: Date = .now,
                          calendar: Calendar = .current, sleepGoal: Double = 8) -> WellnessEstimates {
        let earliestAllowed = now.addingTimeInterval(-Double(lookbackDays) * 86_400)
        let readings = rawReadings.filter { item in
            guard item.value.isFinite, item.value >= 0,
                  item.date <= now, item.date >= earliestAllowed,
                  item.end >= item.date, item.end <= now else { return false }
            if item.metric == .sleepAnalysis && item.end == item.date { return false }
            return true
        }
        let grouped = Dictionary(grouping: readings, by: \.metric).mapValues { items in
            let sources = Dictionary(grouping: items, by: \.source)
            let selected = sources.keys.sorted().max { a, b in
                let aDays = Set((sources[a] ?? []).map { calendar.startOfDay(for: $0.date) }).count
                let bDays = Set((sources[b] ?? []).map { calendar.startOfDay(for: $0.date) }).count
                return aDays < bDays
            }
            return (selected.flatMap { sources[$0] } ?? []).sorted { $0.date < $1.date }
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
        let inactiveHeartRates = heartRates.filter { $0.value > 0 && $0.motion != "active" && !inWorkoutRecovery($0.date) }
        let activeHeartRates = heartRates.filter { $0.motion == "active" }

        var baselineCache: [BaselineKey: [Double]] = [:]
        func baseline(_ metric: HealthMetric, at date: Date, matchingTime: Bool = true) -> [Double] {
            let key = BaselineKey(metric: metric, date: date, matchingTime: matchingTime)
            if let cached = baselineCache[key] { return cached }
            let dayStart = calendar.startOfDay(for: date)
            let windowStart = date.addingTimeInterval(-Double(baselineWindowDays) * 86_400)
            let minute = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
            let sourceItems = metric == .heartRate ? inactiveHeartRates : values(metric)
            let startIndex = lowerBound(sourceItems, windowStart)
            var byDay: [Date: [Double]] = [:]
            var index = startIndex
            while index < sourceItems.count {
                let item = sourceItems[index]
                index += 1
                if item.date >= dayStart { break }
                guard item.value > 0 else { continue }
                if matchingTime {
                    let other = calendar.component(.hour, from: item.date) * 60 + calendar.component(.minute, from: item.date)
                    let distance = abs(minute - other)
                    guard min(distance, 1440 - distance) <= 180 else { continue }
                }
                byDay[calendar.startOfDay(for: item.date), default: []].append(item.value)
            }
            let result = byDay.values.map { median($0) }
            baselineCache[key] = result
            return result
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

        var baselineDays = 0
        func stress(at date: Date) -> (value: Double, date: Date, confidence: String)? {
            guard !isActive(at: date) else { return nil }
            let recentCutoff = date.addingTimeInterval(-90 * 60)
            for metric in [HealthMetric.heartRateVariabilityRMSSD, .heartRateVariability] {
                let items = values(metric)
                var recent: [Reading] = []
                var idx = lowerBound(items, recentCutoff)
                while idx < items.count {
                    let item = items[idx]
                    idx += 1
                    if item.date > date { break }
                    if item.value > 0 && date.timeIntervalSince(item.date) < 90 * 60 && !isActive(at: item.date) {
                        recent.append(item)
                    }
                }
                guard let latest = recent.last else { continue }
                let reference = baseline(metric, at: latest.date)
                baselineDays = max(baselineDays, reference.count)
                guard reference.count >= 7 else { continue }
                let smoothed = median(recent.suffix(3).map { log($0.value) })
                let hrv = -deviation(smoothed, from: reference.map(log), floor: 0.15)
                let hrStart = latest.date.addingTimeInterval(-10 * 60)
                let hrEnd = min(date, latest.date.addingTimeInterval(10 * 60))
                var nearby: [Reading] = []
                var hrIdx = lowerBound(inactiveHeartRates, hrStart)
                while hrIdx < inactiveHeartRates.count {
                    let item = inactiveHeartRates[hrIdx]
                    hrIdx += 1
                    if item.date > hrEnd { break }
                    if !isActive(at: item.date) { nearby.append(item) }
                }
                let hrReference = baseline(.heartRate, at: latest.date)
                let corroborated = !nearby.isEmpty && hrReference.count >= 7
                let activation = corroborated ? 0.7 * hrv + 0.3 * deviation(median(nearby.map(\.value)), from: hrReference, floor: 5) : hrv
                let knownRest = nearby.contains { $0.motion == "sedentary" }
                return (clamp(30 + 20 * activation), latest.date, corroborated && knownRest && reference.count >= 14 ? "high" : corroborated ? "medium" : "low")
            }
            return nil
        }

        // Sleep episodes & true overnight sleeping HR / HRV extraction
        let sleeps = sleepEpisodes(values(.sleepAnalysis).filter { [1.0, 3, 4, 5].contains($0.value) })
        let mainSleeps = sleeps.filter { $0.hours >= 3 }

        func overnightHR(for sleep: Sleep) -> Double? {
            let startIdx = lowerBound(heartRates, sleep.start)
            var samples: [Double] = []
            var idx = startIdx
            while idx < heartRates.count {
                let item = heartRates[idx]
                idx += 1
                if item.date > sleep.end { break }
                if item.value > 0 { samples.append(item.value) }
            }
            if samples.count >= 3 {
                return median(samples)
            }
            let rhrItems = values(.restingHeartRate)
            var rhrIdx = lowerBound(rhrItems, sleep.start)
            var rhrSamples: [Double] = []
            while rhrIdx < rhrItems.count {
                let item = rhrItems[rhrIdx]
                rhrIdx += 1
                if item.date > sleep.end.addingTimeInterval(3600) { break }
                if item.value > 0 { rhrSamples.append(item.value) }
            }
            return rhrSamples.isEmpty ? nil : median(rhrSamples)
        }

        func overnightHRV(_ metric: HealthMetric, for sleep: Sleep) -> Double? {
            let items = values(metric)
            var idx = lowerBound(items, sleep.start)
            var vals: [Double] = []
            while idx < items.count {
                let item = items[idx]
                idx += 1
                if item.date > sleep.end.addingTimeInterval(3600) { break }
                if item.value > 0 { vals.append(item.value) }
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

        func trimp(from start: Date, to end: Date) -> Double {
            guard heartRates.count >= 2 else { return 0 }
            var idx = lowerBound(heartRates, start)
            var total = 0.0
            var previous: Reading?
            while idx < heartRates.count {
                let current = heartRates[idx]
                idx += 1
                if current.date > end { break }
                guard current.value > 0 else { continue }
                if let prev = previous {
                    let dt = current.date.timeIntervalSince(prev.date)
                    if dt > 0 && dt <= 600 {
                        let meanHR = (prev.value + current.value) / 2
                        if meanHR > restingHRRef + 12 || inWorkout(current.date) {
                            let hrr = min(1.0, max(0.0, (meanHR - restingHRRef) / (hrMax - restingHRRef)))
                            if hrr > 0.05 {
                                let minutes = min(dt, 300.0) / 60.0
                                total += minutes * hrr * 0.64 * exp(1.92 * hrr)
                            }
                        }
                    }
                }
                previous = current
            }
            return total
        }

        // Compute daily TRIMP over the last 60 days in a single pass
        var dailyTrimpByDay: [Date: Double] = [:]
        if heartRates.count >= 2 {
            var prev: Reading?
            for current in heartRates where current.value > 0 {
                if let previous = prev {
                    let dt = current.date.timeIntervalSince(previous.date)
                    if dt > 0 && dt <= 600 {
                        let meanHR = (previous.value + current.value) / 2
                        if meanHR > restingHRRef + 12 || inWorkout(current.date) {
                            let hrr = min(1.0, max(0.0, (meanHR - restingHRRef) / (hrMax - restingHRRef)))
                            if hrr > 0.05 {
                                let minutes = min(dt, 300.0) / 60.0
                                let day = calendar.startOfDay(for: current.date)
                                dailyTrimpByDay[day, default: 0] += minutes * hrr * 0.64 * exp(1.92 * hrr)
                            }
                        }
                    }
                }
                prev = current
            }
        }

        // Compute 7d / 28d EWMA training load (Williams et al., BJSM 2017)
        let todayStart = calendar.startOfDay(for: now)
        let activeAwakeTrimp: Double = {
            if let sleep = mainSleeps.last, now.timeIntervalSince(sleep.end) < 30 * 3600 {
                return max(dailyTrimpByDay[todayStart] ?? 0, trimp(from: sleep.end, to: now))
            }
            return dailyTrimpByDay[todayStart] ?? 0
        }()
        func ewmaTrainingLoad() -> WellnessEstimates.TrainingLoad? {
            let candidates: [(String, [Date: Double])] = [
                ("trimp", dailyTrimpByDay),
                ("activeEnergy", Dictionary(grouping: values(.activeEnergy), by: { calendar.startOfDay(for: $0.date) }).mapValues { $0.reduce(0) { $0 + $1.value } }),
                ("exercise", Dictionary(grouping: values(.exerciseMinutes), by: { calendar.startOfDay(for: $0.date) }).mapValues { $0.reduce(0) { $0 + $1.value } }),
                ("steps", Dictionary(grouping: values(.steps), by: { calendar.startOfDay(for: $0.date) }).mapValues { $0.reduce(0) { $0 + $1.value } })
            ]
            for (sourceName, byDay) in candidates {
                let activeDays = byDay.filter { $0.key < todayStart && $0.value > 0 }.count
                guard activeDays >= 7 else { continue }
                let lambdaAcute = 2.0 / 8.0
                let lambdaChronic = 2.0 / 29.0
                var acute = 0.0
                var chronic = 0.0
                var initialized = false
                for offset in stride(from: 27, through: 0, by: -1) {
                    guard let day = calendar.date(byAdding: .day, value: -offset, to: todayStart) else { continue }
                    let dayLoad = (offset == 0 && sourceName == "trimp") ? activeAwakeTrimp : (byDay[day] ?? 0)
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
                    todayTrimp: round1(activeAwakeTrimp),
                    acute7d: round1(acute),
                    chronic28d: round1(chronic),
                    ratio: ratio,
                    source: sourceName
                )
            }
            return nil
        }

        // Sleep Regularity Index (SRI, 0...100, Phillips 2017 / Windred SLEEP 2024)
        func computeSleepRegularity() -> Double? {
            guard !sleeps.isEmpty else { return nil }
            let windowDays = 14
            guard let windowStart = calendar.date(byAdding: .day, value: -windowDays, to: todayStart) else { return nil }
            var activeDayIndices: Set<Int> = []
            for s in sleeps {
                if let d1 = calendar.dateComponents([.day], from: windowStart, to: calendar.startOfDay(for: s.start)).day, d1 >= 0, d1 <= windowDays {
                    activeDayIndices.insert(d1)
                }
                if let d2 = calendar.dateComponents([.day], from: windowStart, to: calendar.startOfDay(for: s.end)).day, d2 >= 0, d2 <= windowDays {
                    activeDayIndices.insert(d2)
                }
            }
            guard activeDayIndices.count >= 5 else { return nil }
            // 96 epochs of 15 minutes per day
            let epochsPerDay = 96
            let totalDays = windowDays + 1
            var grid = Array(repeating: Array(repeating: false, count: epochsPerDay), count: totalDays)
            for s in sleeps where s.end > windowStart && s.start < now {
                let clampedStart = max(s.start, windowStart)
                let clampedEnd = min(s.end, now)
                let startEpoch = Int(clampedStart.timeIntervalSince(windowStart) / 900)
                let endEpoch = Int(ceil(clampedEnd.timeIntervalSince(windowStart) / 900))
                for epoch in max(0, startEpoch)..<min(totalDays * epochsPerDay, endEpoch) {
                    grid[epoch / epochsPerDay][epoch % epochsPerDay] = true
                }
            }
            var pairs = 0
            var matches = 0
            for day in 0..<(totalDays - 1) {
                guard activeDayIndices.contains(day) && activeDayIndices.contains(day + 1) else { continue }
                for epoch in 0..<epochsPerDay {
                    pairs += 1
                    if grid[day][epoch] == grid[day + 1][epoch] {
                        matches += 1
                    }
                }
            }
            guard pairs >= 5 * epochsPerDay else { return nil }
            let pSame = Double(matches) / Double(pairs)
            return round1(clamp(-100.0 + 200.0 * pSame))
        }

        let active = isActive(at: now)
        let currentStress = stress(at: now)
        var context: [String] = []
        var stressScore = currentStress.map {
            WellnessEstimates.Score(value: Int($0.value.rounded()), measuredAt: $0.date.ISO8601Format(),
                validUntil: $0.date.addingTimeInterval(90 * 60).ISO8601Format(), confidence: $0.confidence)
        }
        if active { context.append("Recent activity; stress is withheld during exertion and workout recovery.") }

        // Multi-vital physiological strain radar (Oura / smartwatch multi-signal outlier pattern)
        var vitalOutliers: [String] = []
        var extremeVitalShift = false
        for metric in [HealthMetric.sleepingWristTemperature, .respiratoryRate, .bloodOxygen, .breathingDisturbances] {
            guard let latest = values(metric).last, now.timeIntervalSince(latest.date) < 36 * 3600 else { continue }
            let reference = baseline(metric, at: latest.date, matchingTime: false)
            guard reference.count >= 7 else { continue }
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
            let previous = mainSleeps.filter { $0.end < sleep.start }
            let sleepDays = Set(previous.map { calendar.startOfDay(for: $0.end) }).count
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
                let recent7dEntries = (priorNightHRVs + (lastNightHRV.map { [(sleep.end, $0)] } ?? []))
                    .filter { now.timeIntervalSince($0.end) <= 7 * 86_400 }
                let allRecent7d = Dictionary(grouping: recent7dEntries, by: { calendar.startOfDay(for: $0.end) })
                    .values.map { median($0.map(\.value)) }
                let baselineVals = priorNightHRVs.map(\.value)
                guard baselineVals.count >= 7 else { continue }
                baselineDays = max(baselineDays, baselineVals.count)
                let baselineLogs = baselineVals.map(log)
                let centerLog = median(baselineLogs)
                let spreadLog = max(0.10, 1.4826 * median(baselineLogs.map { abs($0 - centerLog) }))
                if let lastNightHRV {
                    let z = deviation(log(lastNightHRV), from: baselineLogs, floor: 0.15)
                    overnightHRVZ = z
                    if z <= -1.5 { vitalOutliers.append("Overnight HRV") }
                }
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
                    if let hrvZ = overnightHRVZ {
                        rWeighted += clamp(72 + 14 * hrvZ) * 0.35
                        rWeight += 0.35
                    }
                    if let hrZ = overnightHRZ {
                        rWeighted += clamp(72 - 14 * hrZ) * 0.25
                        rWeight += 0.25
                    }
                    readinessValue = WellnessEstimates.Readiness(
                        score: Int(clamp(rWeighted / rWeight).rounded()),
                        status: status,
                        hrv7dRollingMs: round1(exp(meanLog)),
                        hrvBaselineMs: round1(exp(centerLog)),
                        hrv7dCVPercent: round1(cvPercent),
                        nightsInWindow: allRecent7d.count
                    )
                }
                break
            }

            if vitalOutliers.count >= 2 {
                context.append("Multiple overnight vitals shifted from baseline (\(vitalOutliers.prefix(3).joined(separator: ", "))); recovery may be strained.")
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
                } else {
                    for metric in [HealthMetric.heartRateVariabilityRMSSD, .heartRateVariability] {
                        let overnight = values(metric).filter { $0.date >= sleep.start && $0.date <= sleep.end.addingTimeInterval(3600) && $0.value > 0 }
                        guard !overnight.isEmpty else { continue }
                        let reference = baseline(metric, at: sleep.start, matchingTime: false)
                        guard reference.count >= 7 else { continue }
                        let z = deviation(median(overnight.map { log($0.value) }), from: reference.map(log), floor: 0.15)
                        weighted += clamp(75 + 12 * z) * 0.25
                        weight += 0.25
                        recoverySignals += 1
                        break
                    }
                }

                if let hrZ = overnightHRZ {
                    weighted += clamp(75 - 12 * hrZ) * 0.15
                    weight += 0.15
                    recoverySignals += 1
                } else {
                    let overnight = values(.restingHeartRate).filter { $0.date >= sleep.start && $0.date <= sleep.end.addingTimeInterval(3600) && $0.value > 0 }
                    let reference = baseline(.restingHeartRate, at: sleep.start, matchingTime: false)
                    if !overnight.isEmpty, reference.count >= 7 {
                        let z = -deviation(median(overnight.map(\.value)), from: reference, floor: 3)
                        weighted += clamp(75 + 12 * z) * 0.15
                        weight += 0.15
                        recoverySignals += 1
                    }
                }

                // Exponentially decayed 10-day sleep debt (tau = 4 days)
                let recentSleeps = Array(previous.suffix(9)) + [sleep]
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
                if priorTrimpDays.count >= 7, median(priorTrimpDays) > 0 {
                    activityDrain = min(30, 20 * trimp(from: sleep.end, to: now) / median(priorTrimpDays))
                } else {
                    for metric in [HealthMetric.activeEnergy, .exerciseMinutes, .steps] {
                        let daily = Dictionary(grouping: values(metric).filter { $0.date < sleep.start }, by: { calendar.startOfDay(for: $0.date) }).values.map { $0.reduce(0) { $0 + $1.value } }
                        if daily.count >= 7, median(daily) > 0 {
                            activityDrain = min(30, 20 * load(metric, from: sleep.end, to: now) / median(daily))
                            break
                        }
                    }
                }

                // Daytime stress drain + autonomic balance (Firstbeat stress vs. recovery minutes)
                var stressDrain = 0.0
                var restRecharge = 0.0
                var covered = 0
                var stressMins = 0
                var recoveryMins = 0
                var activeMins = 0
                var observedMins = 0
                var point = sleep.end.addingTimeInterval(15 * 60)
                while point <= now {
                    if isActive(at: point) {
                        activeMins += 15
                    } else if let observation = stress(at: point), point.timeIntervalSince(observation.date) <= 30 * 60 {
                        stressDrain += max(0, observation.value - 30) / 70 * 1.5
                        restRecharge += observation.value < 25 ? 0.25 : 0
                        covered += 1
                        observedMins += 15
                        if observation.value >= 55 { stressMins += 15 }
                        else if observation.value <= 25 { recoveryMins += 15 }
                    }
                    point = point.addingTimeInterval(15 * 60)
                }
                if observedMins > 0 || activeMins > 0 {
                    autonomicBalanceValue = WellnessEstimates.AutonomicBalance(
                        stressMinutes: stressMins,
                        recoveryMinutes: recoveryMins,
                        activeMinutes: activeMins,
                        observedMinutes: observedMins
                    )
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
                let value = clamp(remaining + circadianAdjustment + min(10, naps * 8) + min(5, restRecharge))

                let freshSignal = [HealthMetric.heartRate, .heartRateVariability, .heartRateVariabilityRMSSD]
                    .compactMap { values($0).last(where: { $0.value > 0 && now.timeIntervalSince($0.date) < 90 * 60 })?.date }
                    .max()
                let hasConfidencePenalty = extremeVitalShift || vitalOutliers.count >= 2 || active
                if let freshSignal {
                    let coverage = awakeHours > 0 ? Double(covered) / max(1, awakeHours * 4) : 1
                    let confidence = !hasConfidencePenalty && recoverySignals >= 2 && sleepDays >= 14 && coverage >= 0.5 ? "high" : recoverySignals > 0 && coverage >= 0.25 ? "medium" : "low"
                    energyScore = .init(value: Int(value.rounded()), measuredAt: freshSignal.ISO8601Format(),
                        validUntil: freshSignal.addingTimeInterval(90 * 60).ISO8601Format(), confidence: hasConfidencePenalty ? "low" : confidence)
                }
                if Double(covered) / max(1, awakeHours * 4) < 0.25 { context.append("Sparse daytime HRV; energy uses sleep, circadian timing and available activity.") }
            }
        }

        if (extremeVitalShift || vitalOutliers.count >= 2 || active), let score = stressScore {
            stressScore = .init(value: score.value, measuredAt: score.measuredAt, validUntil: score.validUntil, confidence: "low")
        }

        let vitalsSummary: WellnessEstimates.VitalsSummary? = baselineDays >= 7 ? WellnessEstimates.VitalsSummary(
            status: vitalOutliers.count >= 2 ? "elevated" : vitalOutliers.count == 1 ? "mild" : "normal",
            outlierCount: vitalOutliers.count,
            outliers: vitalOutliers
        ) : nil

        baselineDays = min(baselineWindowDays, baselineDays)
        let state = active ? "active" : stressScore != nil || energyScore != nil ? "ready" : baselineDays < 7 ? "calibrating" : "unavailable"
        if energyScore == nil { context.append("Energy needs a recent main sleep, seven prior sleep days and a recent heart signal.") }
        if stressScore == nil && !active { context.append("Stress needs recent HRV and seven prior days at a similar time.") }

        return WellnessEstimates(
            algorithm: "pulsewire-wellness-v3",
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

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    private static func deviation(_ value: Double, from baseline: [Double], floor: Double) -> Double {
        let center = median(baseline)
        let spread = max(floor, 1.4826 * median(baseline.map { abs($0 - center) }))
        return min(3, max(-3, (value - center) / spread))
    }

    private static func clamp(_ value: Double) -> Double { min(100, max(0, value)) }
    private static func round1(_ value: Double) -> Double { (value * 10).rounded() / 10 }
}
