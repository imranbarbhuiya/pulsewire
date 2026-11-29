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

    var slackText: String {
        let stressText = stress.map { "~\($0.value)" } ?? (state == "active" ? "Active" : "—")
        return "Stress \(stressText) · Energy \(energy.map { "~\($0.value)" } ?? "—") (est.)"
    }

    var expiresAt: Date? {
        [stress, energy].compactMap { $0 }.compactMap { try? Date($0.validUntil, strategy: .iso8601) }.min()
    }
}

enum WellnessCalculator {
    static let usedMetrics: Set<HealthMetric> = [
        .sleepAnalysis, .heartRate, .restingHeartRate,
        .heartRateVariability, .heartRateVariabilityRMSSD,
        .bloodOxygen, .sleepingWristTemperature, .respiratoryRate,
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
        let earliestAllowed = now.addingTimeInterval(-29 * 86_400)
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
        let heartRates = values(.heartRate)
        let inactiveHeartRates = heartRates.filter { $0.value > 0 && $0.motion != "active" && !inWorkoutRecovery($0.date) }
        let activeHeartRates = heartRates.filter { $0.motion == "active" }
        var baselineCache: [BaselineKey: [Double]] = [:]
        func baseline(_ metric: HealthMetric, at date: Date, matchingTime: Bool = true) -> [Double] {
            let key = BaselineKey(metric: metric, date: date, matchingTime: matchingTime)
            if let cached = baselineCache[key] { return cached }
            let dayStart = calendar.startOfDay(for: date)
            let windowStart = date.addingTimeInterval(-28 * 86_400)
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
        let active = isActive(at: now)
        let currentStress = stress(at: now)
        var context: [String] = []
        var stressScore = currentStress.map {
            WellnessEstimates.Score(value: Int($0.value.rounded()), measuredAt: $0.date.ISO8601Format(),
                validUntil: $0.date.addingTimeInterval(90 * 60).ISO8601Format(), confidence: $0.confidence)
        }
        if active { context.append("Recent activity; stress is withheld during exertion and workout recovery.") }
        for metric in [HealthMetric.sleepingWristTemperature, .respiratoryRate, .bloodOxygen] {
            if let latest = values(metric).last, now.timeIntervalSince(latest.date) < 36 * 3600 {
                let reference = baseline(metric, at: latest.date, matchingTime: false)
                let floor = metric == .bloodOxygen ? 0.01 : metric == .sleepingWristTemperature ? 0.2 : 1
                if reference.count >= 7 && abs(deviation(latest.value, from: reference, floor: floor)) >= 3 {
                    context.append("\(metric.rawValue) differs from your baseline; interpretation is less certain.")
                }
            }
        }
        if !context.isEmpty, let score = stressScore {
            stressScore = .init(value: score.value, measuredAt: score.measuredAt, validUntil: score.validUntil, confidence: "low")
        }
        let sleeps = sleepEpisodes(values(.sleepAnalysis).filter { [1.0, 3, 4, 5].contains($0.value) })
        let mainSleeps = sleeps.filter { $0.hours >= 3 }
        var energyScore: WellnessEstimates.Score?
        if let sleep = mainSleeps.last, now.timeIntervalSince(sleep.end) < 30 * 3600 {
            let previous = mainSleeps.filter { $0.end < sleep.start }
            let sleepDays = Set(previous.map { calendar.startOfDay(for: $0.end) }).count
            baselineDays = max(baselineDays, sleepDays)
            if sleepDays >= 7 {
                let goal = min(10, max(6, sleepGoal.isFinite ? sleepGoal : 8))
                let sleepQuality = 80 * min(1, sleep.hours / goal) + 20 * sleep.continuity
                var weighted = sleepQuality * 0.6
                var weight = 0.6
                var recoverySignals = 0
                for metric in [HealthMetric.heartRateVariabilityRMSSD, .heartRateVariability, .restingHeartRate] {
                    if metric != .restingHeartRate && recoverySignals > 0 { continue }
                    let overnight = values(metric).filter { $0.date >= sleep.start && $0.date <= sleep.end.addingTimeInterval(3600) && $0.value > 0 }
                    guard !overnight.isEmpty else { continue }
                    let reference = baseline(metric, at: sleep.start, matchingTime: false)
                    guard reference.count >= 7 else { continue }
                    let isHR = metric == .restingHeartRate
                    let z = isHR ? -deviation(median(overnight.map(\.value)), from: reference, floor: 3)
                        : deviation(median(overnight.map { log($0.value) }), from: reference.map(log), floor: 0.15)
                    let contribution = isHR ? 0.15 : 0.25
                    weighted += clamp(75 + 12 * z) * contribution
                    weight += contribution
                    recoverySignals += 1
                }
                let debt = (previous.suffix(2).map(\.hours) + [sleep.hours]).reduce(0) { $0 + max(0, goal - $1) } / 3
                let awakeHours = max(0, now.timeIntervalSince(sleep.end) / 3600)
                var activityDrain = 0.0
                for metric in [HealthMetric.activeEnergy, .exerciseMinutes, .steps] {
                    let daily = Dictionary(grouping: values(metric).filter { $0.date < sleep.start }, by: { calendar.startOfDay(for: $0.date) }).values.map { $0.reduce(0) { $0 + $1.value } }
                    if daily.count >= 7, median(daily) > 0 {
                        activityDrain = min(30, 20 * load(metric, from: sleep.end, to: now) / median(daily))
                        break
                    }
                }
                var stressDrain = 0.0
                var restRecharge = 0.0
                var covered = 0
                var point = sleep.end.addingTimeInterval(15 * 60)
                while point <= now {
                    if let observation = stress(at: point), point.timeIntervalSince(observation.date) <= 30 * 60 {
                        stressDrain += max(0, observation.value - 30) / 70 * 1.5
                        restRecharge += observation.value < 25 ? 0.25 : 0
                        covered += 1
                    }
                    point = point.addingTimeInterval(15 * 60)
                }
                let naps = sleeps.filter { $0.start > sleep.end && $0.hours < 3 }.reduce(0) { $0 + $1.hours }
                let morningReserve = clamp(weighted / weight - debt * 4)
                let accumulatedLoad = awakeHours * 2 + activityDrain + stressDrain
                let remaining = morningReserve > 0 ? morningReserve * exp(-accumulatedLoad / morningReserve) : 0
                let value = clamp(remaining + min(10, naps * 8) + min(5, restRecharge))
                let freshSignal = [HealthMetric.heartRate, .heartRateVariability, .heartRateVariabilityRMSSD]
                    .compactMap { values($0).last(where: { $0.value > 0 && now.timeIntervalSince($0.date) < 90 * 60 })?.date }
                    .max()
                if let freshSignal {
                    let coverage = awakeHours > 0 ? Double(covered) / max(1, awakeHours * 4) : 1
                    let confidence = context.isEmpty && recoverySignals >= 2 && sleepDays >= 14 && coverage >= 0.5 ? "high" : recoverySignals > 0 && coverage >= 0.25 ? "medium" : "low"
                    energyScore = .init(value: Int(value.rounded()), measuredAt: freshSignal.ISO8601Format(),
                        validUntil: freshSignal.addingTimeInterval(90 * 60).ISO8601Format(), confidence: context.isEmpty ? confidence : "low")
                }
                if Double(covered) / max(1, awakeHours * 4) < 0.25 { context.append("Sparse daytime HRV; energy uses sleep, elapsed wake time and available activity.") }
            }
        }
        baselineDays = min(29, baselineDays)
        let state = active ? "active" : stressScore != nil || energyScore != nil ? "ready" : baselineDays < 7 ? "calibrating" : "unavailable"
        if energyScore == nil { context.append("Energy needs a recent main sleep, seven prior sleep days and a recent heart signal.") }
        if stressScore == nil && !active { context.append("Stress needs recent HRV and seven prior days at a similar time.") }
        return WellnessEstimates(algorithm: "pulsewire-wellness-v2", calculatedAt: now.ISO8601Format(), stress: stressScore,
            energy: energyScore, state: state, baselineDays: baselineDays, context: context,
            inputMetrics: grouped.keys.map(\.rawValue).sorted())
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
}
