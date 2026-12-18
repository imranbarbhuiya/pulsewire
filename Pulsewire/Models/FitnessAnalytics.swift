import Foundation

/// One recorded workout with the heart rate evidence behind its strain.
struct WorkoutSummary: Codable, Equatable, Sendable {
    enum StrainBasis: String, Codable, Sendable {
        /// Strain comes from heart rate measured during the workout.
        case heartRate
        /// Too little heart rate was recorded, so strain comes from the workout effort score.
        case effort
    }

    let start: Date
    let end: Date
    /// `HKWorkoutActivityType` raw value.
    let activityType: UInt?
    /// 0...21, nil when neither enough heart rate nor an effort score is available.
    let strain: Double?
    let averageHR: Double?
    let peakHR: Double?
    /// Drop in beats per minute one minute after the workout ended.
    let recoveryHR: Double?
    /// 1...10 effort score. A manually entered score wins over an estimated one.
    let effort: Double?
    /// Minutes in five heart rate reserve zones: 50-60, 60-70, 70-80, 80-90 and 90-100%.
    let zoneMinutes: [Double]
    /// Share of the workout's duration covered by heart rate samples, 0...1.
    let coverage: Double
    var strainBasis: StrainBasis? = nil
}

/// One local calendar day. Missing data stays nil rather than zero.
struct FitnessDay: Codable, Equatable, Sendable {
    /// Local start of day.
    let date: Date
    /// 0...21 cardio strain, nil when the day has too little heart rate to judge.
    let strain: Double?
    let steps: Int?
    let exerciseMinutes: Int?
    /// Kilocalories.
    let activeEnergy: Double?
    let workouts: [WorkoutSummary]
    /// Plain description of what the strain is based on.
    let source: String
    /// Share of the day (elapsed part for today) covered by heart rate samples, 0...1.
    var coverage: Double = 0
}

/// Cardio strain from heart rate reserve.
///
/// Each stretch of exertion adds `minutes × r × 0.64 × e^(1.92 r)`, where `r` is the share of
/// the personal heart rate reserve between resting and maximum heart rate. A day's load maps to
/// 0...21 with `7 × ln(1 + load / 20)`, so each extra point takes more work than the last.
/// Resting and maximum heart rate come from the person's own readings in the window.
enum FitnessAnalytics {
    static let maximumStrain = 21.0
    /// Lower heart rate reserve bound of each zone.
    static let zoneLowerBounds = [0.5, 0.6, 0.7, 0.8, 0.9]
    /// Samples further apart than this leave the time between them unobserved.
    static let maximumGap: TimeInterval = 10 * 60
    /// A day needs this much heart rate coverage (or a workout with strain) before it gets a strain.
    static let minimumDayCoverage = 0.2
    /// A workout needs this much heart rate coverage for a heart rate based strain.
    static let minimumWorkoutCoverage = 0.5
    /// Outside workouts, heart rate without motion context counts as exertion from this reserve.
    static let unlabelledExertionReserve = 0.4
    static let targetWindowDays = 28
    static let minimumTargetDays = 7

    struct Profile: Equatable, Sendable {
        let restingHR: Double
        let maxHR: Double
        let restingEstimated: Bool

        func reserve(_ heartRate: Double) -> Double {
            min(1, max(0, (heartRate - restingHR) / (maxHR - restingHR)))
        }
    }

    /// Training impulse for time spent at a share of heart rate reserve.
    static func load(minutes: Double, reserve: Double) -> Double {
        minutes * reserve * 0.64 * exp(1.92 * reserve)
    }

    /// Maps accumulated load to the 0...21 strain scale.
    static func strain(load: Double) -> Double {
        round1(min(maximumStrain, 7 * log1p(max(0, load) / 20)))
    }

    static func days(readings: [WellnessCalculator.Reading], now: Date, calendar: Calendar) -> [FitnessDay] {
        let days = DayGrid(now: now, calendar: calendar)
        let windowStart = days.starts[0]
        let grouped = Dictionary(grouping: readings.filter { isValid($0, now: now, windowStart: windowStart) }, by: \.metric)
            .mapValues { $0.sorted(by: chronological) }
        func values(_ metric: HealthMetric) -> [WellnessCalculator.Reading] { grouped[metric] ?? [] }

        // Heart rate: one value per minute from the day's densest source, so overlapping
        // devices never count the same minute twice.
        let heart = values(.heartRate).filter { $0.date >= windowStart }
        var sampleCounts: [Int: [String: Int]] = [:]
        for item in heart {
            if let day = days.index(item.date) { sampleCounts[day, default: [:]][item.source, default: 0] += 1 }
        }
        var points: [Point] = []
        var heartSources: [Int: Set<String>] = [:]
        var bucketStart = 0
        while bucketStart < heart.count {
            // `heart` is sorted, so each minute is a contiguous run.
            let minute = (heart[bucketStart].date.timeIntervalSinceReferenceDate / 60).rounded(.down)
            var bucketEnd = bucketStart + 1
            while bucketEnd < heart.count, (heart[bucketEnd].date.timeIntervalSinceReferenceDate / 60).rounded(.down) == minute {
                bucketEnd += 1
            }
            let bucket = heart[bucketStart..<bucketEnd]
            bucketStart = bucketEnd
            guard let first = bucket.first, let day = days.index(first.date) else { continue }
            let rank = sampleCounts[day] ?? [:]
            var source = first.source
            for item in bucket where item.source != source {
                let candidate = rank[item.source] ?? 0, current = rank[source] ?? 0
                if candidate > current || (candidate == current && item.source < source) { source = item.source }
            }
            var time = 0.0, total = 0.0, count = 0.0
            var active = false, seated = true
            for item in bucket where item.source == source {
                time += item.date.timeIntervalSinceReferenceDate
                total += item.value
                count += 1
                active = active || item.motion == "active"
                seated = seated && item.motion == "sedentary"
            }
            points.append(Point(time: Date(timeIntervalSinceReferenceDate: time / count), heartRate: total / count,
                                motion: active ? .active : seated ? .seated : .unknown))
            heartSources[day, default: []].insert(source)
        }

        let profile = makeProfile(points: points, resting: values(.restingHeartRate).map(\.value), days: days)
        let workouts = deduplicatedWorkouts(values(.workouts))
        func inWorkout(_ date: Date) -> Bool { workouts.contains { $0.start <= date && date <= $0.end } }

        var segments: [Segment] = []
        if let profile {
            for (previous, current) in zip(points, points.dropFirst()) {
                let gap = current.time.timeIntervalSince(previous.time)
                guard gap > 0, gap <= maximumGap else { continue }
                let reserve = profile.reserve((previous.heartRate + current.heartRate) / 2)
                let moving = previous.motion == .active && current.motion == .active
                let seated = previous.motion == .seated || current.motion == .seated
                let exertion = (inWorkout(previous.time) && inWorkout(current.time)) || moving
                    || (!seated && reserve >= unlabelledExertionReserve)
                segments.append(Segment(start: previous.time, end: current.time,
                                        heartRate: (previous.heartRate + current.heartRate) / 2,
                                        reserve: reserve, exertion: exertion))
            }
        }

        var covered = Array(repeating: 0.0, count: days.count)
        var dayLoad = Array(repeating: 0.0, count: days.count)
        for segment in segments {
            days.spread(segment.start, segment.end) { day, seconds in
                covered[day] += seconds
                if segment.exertion { dayLoad[day] += load(minutes: seconds / 60, reserve: segment.reserve) }
            }
        }

        var summaries: [Int: [WorkoutSummary]] = [:]
        var strainDays = Set<Int>()
        var effortDays: [Int: Int] = [:]
        for workout in workouts {
            let summary = summarize(workout, profile: profile, segments: segments, points: points, heart: heart,
                                    recoveries: values(.heartRateRecovery),
                                    effort: matchedEffort(values(.workoutEffort), workout)
                                        ?? matchedEffort(values(.estimatedWorkoutEffort), workout))
            let duration = workout.end.timeIntervalSince(workout.start)
            if summary.strain != nil {
                days.spread(workout.start, workout.end) { day, _ in strainDays.insert(day) }
            }
            if summary.strainBasis == .effort, let effort = summary.effort {
                // Only the unobserved part of the workout is filled in from effort.
                let extra = load(minutes: duration / 60, reserve: effort / 10) * (1 - summary.coverage)
                days.spread(workout.start, workout.end) { day, seconds in
                    dayLoad[day] += extra * seconds / duration
                    effortDays[day, default: 0] += 1
                }
            }
            if let day = days.index(workout.start) { summaries[day, default: []].append(summary) }
        }

        let steps = dailyTotals(values(.steps), days: days)
        let exercise = dailyTotals(values(.exerciseMinutes), days: days)
        let energy = dailyTotals(values(.activeEnergy), days: days)
        let observedDays = Set(heartSources.keys).union(summaries.keys).union(steps.keys).union(exercise.keys).union(energy.keys)
        guard let first = observedDays.min() else { return [] }

        return (first..<days.count).map { day in
            let elapsed = min(now, days.starts[day + 1]).timeIntervalSince(days.starts[day])
            let coverage = elapsed > 0 ? min(1, covered[day] / elapsed) : 0
            let measured = coverage >= minimumDayCoverage || strainDays.contains(day)
            let strain = measured ? self.strain(load: dayLoad[day]) : nil
            return FitnessDay(
                date: days.starts[day], strain: strain,
                steps: steps[day].map { Int($0.rounded()) },
                exerciseMinutes: exercise[day].map { Int($0.rounded()) },
                activeEnergy: energy[day].map { $0.rounded() },
                workouts: summaries[day] ?? [],
                source: describe(coverage: coverage, today: day == days.count - 1, strain: strain,
                                 sources: heartSources[day]?.count ?? 0, effortWorkouts: effortDays[day] ?? 0,
                                 profile: profile),
                coverage: round2(coverage))
        }
    }

    /// A strain range relative to the person's own last four weeks, nudged by recovery (0...100).
    /// It describes typical personal load, not a medical or training prescription.
    static func target(days: [FitnessDay], recovery: Int?, now: Date, calendar: Calendar) -> ClosedRange<Double>? {
        let today = calendar.startOfDay(for: now)
        guard let windowStart = calendar.date(byAdding: .day, value: -targetWindowDays, to: today),
              let weekStart = calendar.date(byAdding: .day, value: -7, to: today) else { return nil }
        let prior = days.filter { $0.date >= windowStart && $0.date < today }
            .compactMap { day in day.strain.map { (date: day.date, strain: $0) } }
        guard prior.count >= minimumTargetDays else { return nil }
        let strains = prior.map(\.strain)
        let typical = quantile(strains, 0.5)
        let spread = max(2, quantile(strains, 0.75) - quantile(strains, 0.25))
        let readiness = recovery.map { (Double(min(100, max(0, $0))) - 50) / 50 } ?? 0
        var center = typical + readiness * spread / 2

        // A recent week well above the four-week average pulls the range down.
        let recent = prior.filter { $0.date >= weekStart }.map(\.strain)
        let chronic = mean(strains)
        if recent.count >= 3, chronic > 0.5 {
            let ratio = mean(recent) / chronic
            if ratio > 1.3 { center -= min(spread / 2, (ratio - 1.3) * typical) }
        }

        let ceiling = min(maximumStrain, (strains.max() ?? 0) + 1)
        var upper = min(ceiling, center + spread / 2)
        var lower = max(0, center - spread / 2)
        if upper - lower < 1 {
            lower = max(0, upper - 1)
            upper = min(maximumStrain, max(upper, lower + 1))
        }
        return round1(lower)...round1(upper)
    }
}

private extension FitnessAnalytics {
    typealias Reading = WellnessCalculator.Reading

    struct Point {
        enum Motion { case active, seated, unknown }

        let time: Date
        let heartRate: Double
        let motion: Motion
    }

    struct Segment {
        let start: Date
        let end: Date
        let heartRate: Double
        let reserve: Double
        let exertion: Bool
    }

    struct Workout {
        let start: Date
        let end: Date
        var activityType: UInt?
    }

    /// Local calendar days of the window. Day lengths follow the calendar, so DST days are 23 or 25 hours.
    struct DayGrid {
        /// Start of each day, followed by the start of tomorrow.
        let starts: [Date]
        var count: Int { starts.count - 1 }

        init(now: Date, calendar: Calendar) {
            let today = calendar.startOfDay(for: now)
            var starts: [Date] = []
            for offset in -(WellnessCalculator.lookbackDays - 1)...1 {
                guard let date = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
                let start = calendar.startOfDay(for: date)
                if starts.last.map({ start > $0 }) ?? true { starts.append(start) }
            }
            self.starts = starts
        }

        func index(_ date: Date) -> Int? {
            guard let first = starts.first, let last = starts.last, date >= first, date < last else { return nil }
            var low = 0
            var high = count - 1
            while low < high {
                let mid = (low + high + 1) / 2
                if starts[mid] <= date { low = mid } else { high = mid - 1 }
            }
            return low
        }

        /// Calls `body` with each day the interval overlaps and the overlapping seconds.
        func spread(_ start: Date, _ end: Date, _ body: (Int, TimeInterval) -> Void) {
            let lower = max(start, starts[0])
            let upper = min(end, starts[count])
            guard upper > lower, var day = index(lower) else { return }
            while day < count, starts[day] < upper {
                let seconds = min(upper, starts[day + 1]).timeIntervalSince(max(lower, starts[day]))
                if seconds > 0 { body(day, seconds) }
                day += 1
            }
        }
    }

    static func chronological(_ lhs: Reading, _ rhs: Reading) -> Bool {
        if lhs.date != rhs.date { return lhs.date < rhs.date }
        if lhs.end != rhs.end { return lhs.end < rhs.end }
        if lhs.source != rhs.source { return lhs.source < rhs.source }
        return lhs.value < rhs.value
    }

    // Broad input quality bounds, not thresholds for interpreting a person's health.
    static func isValid(_ item: Reading, now: Date, windowStart: Date) -> Bool {
        guard item.value.isFinite, item.value >= 0, item.date <= now, item.end >= item.date,
              item.end <= now, item.end >= windowStart else { return false }
        switch item.metric {
        case .heartRate, .restingHeartRate: return (20...250).contains(item.value)
        case .heartRateRecovery: return item.value <= 150
        case .workoutEffort, .estimatedWorkoutEffort: return item.value > 0 && item.value <= 10
        case .workouts: return item.end > item.date
        case .steps, .exerciseMinutes, .activeEnergy: return true
        default: return false
        }
    }

    static func makeProfile(points: [Point], resting: [Double], days: DayGrid) -> Profile? {
        guard !points.isEmpty else { return nil }
        let estimated = resting.isEmpty
        let rest = min(100, max(35, estimated ? quantile(points.map(\.heartRate), 0.05) : quantile(resting, 0.5)))
        // Middle of the three highest daily peaks, so one artefact cannot set the maximum.
        let peaks = Dictionary(grouping: points) { days.index($0.time) ?? -1 }
            .values.compactMap { $0.map(\.heartRate).max() }.sorted(by: >).prefix(3)
        let peak = quantile(Array(peaks), 0.5)
        return Profile(restingHR: round1(rest), maxHR: round1(min(220, max(165, rest + 60, peak))), restingEstimated: estimated)
    }

    /// The same session saved by two apps overlaps by more than half of the shorter one; keep the longer.
    static func deduplicatedWorkouts(_ items: [Reading]) -> [Workout] {
        let ranked = items.sorted {
            let left = $0.end.timeIntervalSince($0.date), right = $1.end.timeIntervalSince($1.date)
            if left != right { return left > right }
            return chronological($0, $1)
        }
        var kept: [Workout] = []
        for item in ranked {
            let duration = item.end.timeIntervalSince(item.date)
            if let index = kept.firstIndex(where: { workout in
                let overlap = min(workout.end, item.end).timeIntervalSince(max(workout.start, item.date))
                return overlap > 0.5 * min(duration, workout.end.timeIntervalSince(workout.start))
            }) {
                if kept[index].activityType == nil { kept[index].activityType = item.activityType }
                continue
            }
            kept.append(Workout(start: item.date, end: item.end, activityType: item.activityType))
        }
        return kept.sorted { $0.start < $1.start }
    }

    static func matchedEffort(_ items: [Reading], _ workout: Workout) -> Double? {
        items.last { $0.date <= workout.end.addingTimeInterval(60) && $0.end >= workout.start.addingTimeInterval(-60) }?.value
    }

    static func summarize(_ workout: Workout, profile: Profile?, segments: [Segment], points: [Point],
                          heart: [Reading], recoveries: [Reading], effort: Double?) -> WorkoutSummary {
        let duration = workout.end.timeIntervalSince(workout.start)
        var covered = 0.0
        var weightedHeartRate = 0.0
        var workoutLoad = 0.0
        var zones = Array(repeating: 0.0, count: zoneLowerBounds.count)
        var index = lowerBound(segments.count) { segments[$0].end <= workout.start }
        while index < segments.count, segments[index].start < workout.end {
            let segment = segments[index]
            index += 1
            let seconds = min(segment.end, workout.end).timeIntervalSince(max(segment.start, workout.start))
            guard seconds > 0 else { continue }
            covered += seconds
            weightedHeartRate += segment.heartRate * seconds
            workoutLoad += load(minutes: seconds / 60, reserve: segment.reserve)
            if let zone = zoneLowerBounds.lastIndex(where: { segment.reserve >= $0 }) { zones[zone] += seconds / 60 }
        }
        let first = lowerBound(points.count) { points[$0].time < workout.start }
        let peak = points[first...].prefix { $0.time <= workout.end }.map(\.heartRate).max()
        let coverage = duration > 0 ? min(1, covered / duration) : 0

        var strain: Double?
        var basis: WorkoutSummary.StrainBasis?
        if profile != nil, coverage >= minimumWorkoutCoverage {
            strain = self.strain(load: workoutLoad)
            basis = .heartRate
        } else if let effort {
            // Effort 1...10 is read as 10...100% of heart rate reserve for the whole workout.
            strain = self.strain(load: load(minutes: duration / 60, reserve: effort / 10))
            basis = .effort
        }

        return WorkoutSummary(
            start: workout.start, end: workout.end, activityType: workout.activityType, strain: strain,
            averageHR: covered > 0 ? round1(weightedHeartRate / covered) : nil, peakHR: peak.map(round1),
            recoveryHR: recovery(after: workout, recorded: recoveries, heart: heart).map(round1), effort: effort,
            zoneMinutes: zones.map(round1), coverage: round2(coverage), strainBasis: basis)
    }

    /// Prefers the recorded one-minute recovery. Otherwise uses one source's samples:
    /// the highest rate in the last minute minus the rate about a minute after the end.
    static func recovery(after workout: Workout, recorded: [Reading], heart: [Reading]) -> Double? {
        let end = workout.end
        if let saved = recorded.filter({ $0.date >= end.addingTimeInterval(-120) && $0.date <= end.addingTimeInterval(900) })
            .min(by: { abs($0.date.timeIntervalSince(end)) < abs($1.date.timeIntervalSince(end)) }) {
            return saved.value
        }
        let start = lowerBound(heart.count) { heart[$0].date < workout.start }
        let window = heart[start...].prefix { $0.date <= end.addingTimeInterval(90) }
        let counts = Dictionary(grouping: window.filter { $0.date <= end }, by: \.source).mapValues(\.count)
        guard let source = counts.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key })?.key,
              let final = window.filter({ $0.source == source && $0.date >= end.addingTimeInterval(-60) && $0.date <= end })
                .map(\.value).max(),
              let after = window.filter({ $0.source == source && $0.date >= end.addingTimeInterval(45) })
                .min(by: { abs($0.date.timeIntervalSince(end) - 60) < abs($1.date.timeIntervalSince(end) - 60) })
        else { return nil }
        let drop = final - after.value
        return drop >= 0 ? drop : nil
    }

    /// Daily totals per source, splitting intervals across midnight, then the largest source per day.
    /// Phone and watch both count steps, so adding sources would double count.
    static func dailyTotals(_ items: [Reading], days: DayGrid) -> [Int: Double] {
        var bySource: [Int: [String: Double]] = [:]
        for item in items {
            let duration = item.end.timeIntervalSince(item.date)
            if duration > 0 {
                days.spread(item.date, item.end) { day, seconds in
                    bySource[day, default: [:]][item.source, default: 0] += item.value * seconds / duration
                }
            } else if let day = days.index(item.date) {
                bySource[day, default: [:]][item.source, default: 0] += item.value
            }
        }
        return bySource.compactMapValues { $0.values.max() }
    }

    static func describe(coverage: Double, today: Bool, strain: Double?, sources: Int,
                         effortWorkouts: Int, profile: Profile?) -> String {
        var parts: [String] = []
        let percent = Int((coverage * 100).rounded())
        if coverage > 0 {
            parts.append("Heart rate covers \(percent)% of the \(today ? "day so far" : "day")")
        } else {
            parts.append("No heart rate recorded")
        }
        if sources > 1 { parts.append("\(sources) heart rate sources merged without double counting") }
        if effortWorkouts > 0 {
            parts.append("effort score fills in \(effortWorkouts) workout\(effortWorkouts == 1 ? "" : "s") without enough heart rate")
        }
        if strain != nil, let profile, coverage > 0 {
            let resting = Int(profile.restingHR.rounded())
            parts.append("zones from resting \(resting)\(profile.restingEstimated ? " (estimated)" : "") and max \(Int(profile.maxHR.rounded())) bpm")
        } else if strain == nil, coverage > 0 {
            parts.append("too sparse for strain")
        }
        return parts.joined(separator: " · ")
    }

    /// First index where `isBefore` is false, for a predicate that is true then false.
    static func lowerBound(_ count: Int, _ isBefore: (Int) -> Bool) -> Int {
        var low = 0
        var high = count
        while low < high {
            let mid = (low + high) / 2
            if isBefore(mid) { low = mid + 1 } else { high = mid }
        }
        return low
    }

    static func quantile(_ values: [Double], _ fraction: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let position = Double(sorted.count - 1) * fraction
        let lower = Int(position.rounded(.down))
        let upper = min(sorted.count - 1, lower + 1)
        return sorted[lower] + (sorted[upper] - sorted[lower]) * (position - Double(lower))
    }

    static func mean(_ values: [Double]) -> Double {
        values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
    }

    static func round1(_ value: Double) -> Double { (value * 10).rounded() / 10 }
    static func round2(_ value: Double) -> Double { (value * 100).rounded() / 100 }
}
