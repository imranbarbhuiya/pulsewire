import Foundation

/// One resolved stretch of a sleep episode. `code` is the HealthKit
/// `HKCategoryValueSleepAnalysis` raw value: 0 in bed, 1 asleep (unspecified),
/// 2 awake, 3 core, 4 deep, 5 REM.
struct SleepStageSpan: Codable, Equatable, Sendable {
    let start: Date
    let end: Date
    let code: Int

    var isAsleep: Bool { SleepAnalytics.asleepCodes.contains(code) }
}

/// The main sleep that ended on `wakeDay`, plus the naps taken during that waking day.
struct SleepNight: Codable, Equatable, Sendable {
    /// Local start of the calendar day the main sleep ended on.
    let wakeDay: Date
    /// First and last asleep moment of the main sleep.
    let start: Date
    let end: Date
    /// Asleep minutes in the main sleep (gaps and awake stretches excluded).
    let minutes: Int
    /// Asleep minutes in other episodes that ended on the same wake day.
    let napMinutes: Int
    /// Awake, in-bed and unrecorded minutes between `start` and `end`.
    let awakeMinutes: Int
    /// Wake bouts of at least five minutes between asleep stretches.
    let interruptions: Int
    /// Asleep share of `start...end`, 0...100.
    let efficiency: Int
    /// Goal sufficiency (85) plus continuity (15), 0...100.
    let performance: Int
    let stages: [SleepStageSpan]
}

struct SleepPlan: Codable, Equatable, Sendable {
    let bedtime: Date
    let wake: Date
    /// Asleep minutes planned: goal + debt + activity - nap credit.
    let targetMinutes: Int
    let goalMinutes: Int
    /// Extra minutes added to repay recent shortfall.
    let debtMinutes: Int
    /// Decayed shortfall over the last seven nights before repayment.
    let outstandingDebtMinutes: Int
    /// Extra minutes added for the day's strain.
    let activityMinutes: Int
    /// Minutes removed for naps taken during the waking day before `wake`.
    let napCreditMinutes: Int
}

enum SleepAnalytics {
    static let lookbackDays = 61
    static let asleepCodes: Set<Int> = [1, 3, 4, 5]
    /// Asleep stretches further apart than this belong to separate episodes.
    static let episodeGap: TimeInterval = 90 * 60
    /// Wake bouts shorter than this are normal transitions, not interruptions.
    static let interruptionThreshold: TimeInterval = 5 * 60
    static let mainSleepMinutes = 180
    static let nightOnsetMinutes = 60
    static let recentNights = 7
    static let maxDebtMinutes = 90
    static let maxActivityMinutes = 45
    static let maxExtraMinutes = 120
    static let maxNapCreditMinutes = 60

    /// Overlaps within one source resolve to the most specific stage.
    private static let priority = [4, 5, 3, 2, 1, 0]

    static func goalMinutes(_ goal: Double) -> Int {
        guard goal.isFinite else { return 480 }
        return Int((min(max(goal, 4), 12) * 60).rounded())
    }

    // MARK: - Nights

    static func nights(readings: [WellnessCalculator.Reading], now: Date, calendar: Calendar,
                       goal: Double) -> [SleepNight] {
        guard let cutoff = calendar.date(byAdding: .day, value: -lookbackDays, to: now) else { return [] }
        let goalMinutes = goalMinutes(goal)
        var bySource: [String: [Segment]] = [:]
        for reading in readings where reading.metric == .sleepAnalysis {
            let value = reading.value
            guard value.isFinite, value == value.rounded(), (0...5).contains(value),
                  reading.end > reading.date, reading.end.timeIntervalSince(reading.date) <= 86_400,
                  reading.date < now, reading.end > cutoff else { continue }
            // Samples cannot describe the future; keep only the part that already happened.
            bySource[reading.source, default: []].append(
                Segment(start: reading.date, end: min(reading.end, now), code: Int(value)))
        }
        let sessions = bySource.flatMap { source, raw in Self.sessions(timeline(raw), source: source) }
        let episodes = clusters(sessions).compactMap(merge)

        let byDay = Dictionary(grouping: episodes) { calendar.startOfDay(for: $0.end) }
        var result: [SleepNight] = []
        for (day, dayEpisodes) in byDay {
            let candidates = dayEpisodes.filter { isMainCandidate($0, calendar: calendar) }
            guard let main = candidates.max(by: {
                $0.asleep != $1.asleep ? $0.asleep < $1.asleep : $0.start > $1.start
            }), main.start >= cutoff else { continue }
            let naps = dayEpisodes.filter { $0.start != main.start }.reduce(0) { $0 + $1.asleep }
            result.append(night(main, day: day, napSeconds: naps, goalMinutes: goalMinutes))
        }
        return result.sorted { $0.end < $1.end }
    }

    private static func isMainCandidate(_ episode: Episode, calendar: Calendar) -> Bool {
        let minutes = Int(episode.asleep / 60)
        if minutes >= mainSleepMinutes { return true }
        let hour = calendar.component(.hour, from: episode.start)
        return minutes >= nightOnsetMinutes && (hour >= 18 || hour < 6)
    }

    private static func night(_ episode: Episode, day: Date, napSeconds: TimeInterval,
                              goalMinutes: Int) -> SleepNight {
        var interruptions = 0
        var bout: TimeInterval = 0
        var cursor = episode.start
        for segment in episode.segments {
            bout += max(0, segment.start.timeIntervalSince(cursor))
            if asleepCodes.contains(segment.code) {
                if bout >= interruptionThreshold { interruptions += 1 }
                bout = 0
            } else {
                bout += segment.duration
            }
            cursor = max(cursor, segment.end)
        }
        let span = episode.end.timeIntervalSince(episode.start)
        let efficiency = span > 0 ? min(1, episode.asleep / span) : 0
        let minutes = Int((episode.asleep / 60).rounded())
        let sufficiency = min(1, Double(minutes) / Double(goalMinutes))
        let continuity = efficiency * (1 - min(0.5, 0.05 * Double(interruptions)))
        let performance = Int((85 * sufficiency + 15 * continuity).rounded())
        return SleepNight(
            wakeDay: day, start: episode.start, end: episode.end, minutes: minutes,
            napMinutes: Int((napSeconds / 60).rounded()),
            awakeMinutes: Int((max(0, span - episode.asleep) / 60).rounded()),
            interruptions: interruptions, efficiency: Int((efficiency * 100).rounded()),
            performance: min(100, max(0, performance)),
            stages: episode.segments.map { SleepStageSpan(start: $0.start, end: $0.end, code: $0.code) })
    }

    // MARK: - Plan

    static func plan(nights: [SleepNight], now: Date, calendar: Calendar, goal: Double,
                     wakeMinutes: Int, strain: Double?) -> SleepPlan {
        let goalMinutes = goalMinutes(goal)
        let clock = min(max(wakeMinutes, 0), 24 * 60 - 1)
        var byDay: [Date: SleepNight] = [:]
        for night in nights where night.end <= now {
            let day = calendar.startOfDay(for: night.end)
            if let existing = byDay[day], existing.minutes >= night.minutes { continue }
            byDay[day] = night
        }
        let latestWakeDay = byDay.keys.max()

        // Next wake time after now, skipping a day the person already woke on.
        let today = calendar.startOfDay(for: now)
        var wake = now.addingTimeInterval(Double(clock) * 60)
        for offset in 0...2 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            let candidate = calendar.date(bySettingHour: clock / 60, minute: clock % 60, second: 0, of: day,
                                          matchingPolicy: .nextTime, repeatedTimePolicy: .first,
                                          direction: .forward) ?? day.addingTimeInterval(Double(clock) * 60)
            wake = candidate
            if candidate > now, calendar.startOfDay(for: candidate) != latestWakeDay { break }
        }
        let wakeDay = calendar.startOfDay(for: wake)
        let previousDay = calendar.date(byAdding: .day, value: -1, to: wakeDay) ?? wakeDay

        // Decayed shortfall (tau = 4 days). Surplus offsets at most an hour per night,
        // and days without data are unknown rather than short.
        var debt = 0.0
        for (day, night) in byDay where day < wakeDay {
            guard let ago = calendar.dateComponents([.day], from: day, to: previousDay).day,
                  (0..<recentNights).contains(ago) else { continue }
            let slept = night.minutes + (day == previousDay ? 0 : night.napMinutes)
            let shortfall = min(max(goalMinutes - slept, -60), goalMinutes)
            debt += Double(shortfall) * exp(-Double(ago) / 4)
        }
        let outstanding = max(0, Int(debt.rounded()))
        let debtMinutes = min(maxDebtMinutes, Int((Double(outstanding) / 3).rounded()))

        var activityMinutes = 0
        if let strain, strain.isFinite {
            let load = min(1, max(0, (min(strain, 21) - 10) / 11))
            activityMinutes = Int((Double(maxActivityMinutes) * load).rounded())
        }
        activityMinutes = min(activityMinutes, max(0, maxExtraMinutes - debtMinutes))

        let naps = byDay[previousDay]?.napMinutes ?? 0
        let napCredit = min(maxNapCreditMinutes, Int((Double(min(naps, 90)) * 2 / 3).rounded()))

        let target = goalMinutes + debtMinutes + activityMinutes - napCredit
        return SleepPlan(
            bedtime: wake.addingTimeInterval(-Double(target) * 60), wake: wake, targetMinutes: target,
            goalMinutes: goalMinutes, debtMinutes: debtMinutes, outstandingDebtMinutes: outstanding,
            activityMinutes: activityMinutes, napCreditMinutes: napCredit)
    }

    // MARK: - Timeline building

    private struct Segment {
        var start: Date
        var end: Date
        let code: Int
        var duration: TimeInterval { end.timeIntervalSince(start) }
    }

    private struct Session {
        let source: String
        let segments: [Segment]
        let start: Date
        let end: Date
        /// Extent including directly adjacent awake or in-bed records, so another source
        /// cannot fill time this source already described.
        let coverStart: Date
        let coverEnd: Date
        let asleep: TimeInterval
        let hasStages: Bool
    }

    private struct Episode {
        let start: Date
        let end: Date
        let segments: [Segment]
        let asleep: TimeInterval
    }

    /// Flattens one source's possibly overlapping samples into non-overlapping segments.
    private static func timeline(_ raw: [Segment]) -> [Segment] {
        var events: [(time: Date, code: Int, delta: Int)] = []
        for segment in raw {
            events.append((segment.start, segment.code, 1))
            events.append((segment.end, segment.code, -1))
        }
        events.sort { $0.time < $1.time }
        var counts = [Int](repeating: 0, count: 6)
        var result: [Segment] = []
        var index = 0
        while index < events.count {
            let time = events[index].time
            while index < events.count, events[index].time == time {
                counts[events[index].code] += events[index].delta
                index += 1
            }
            guard index < events.count, let code = priority.first(where: { counts[$0] > 0 }) else { continue }
            let next = events[index].time
            if let last = result.last, last.code == code, last.end == time {
                result[result.count - 1].end = next
            } else {
                result.append(Segment(start: time, end: next, code: code))
            }
        }
        return result
    }

    private static func sessions(_ segments: [Segment], source: String) -> [Session] {
        let asleepIndices = segments.indices.filter { asleepCodes.contains(segments[$0].code) }
        var groups: [ClosedRange<Int>] = []
        for index in asleepIndices {
            if let last = groups.last,
               segments[index].start.timeIntervalSince(segments[last.upperBound].end) <= episodeGap {
                groups[groups.count - 1] = last.lowerBound...index
            } else {
                groups.append(index...index)
            }
        }
        return groups.map { group in
            var low = group.lowerBound
            while low > 0, !asleepCodes.contains(segments[low - 1].code),
                  segments[low - 1].end >= segments[low].start.addingTimeInterval(-60) { low -= 1 }
            var high = group.upperBound
            while high < segments.count - 1, !asleepCodes.contains(segments[high + 1].code),
                  segments[high + 1].start <= segments[high].end.addingTimeInterval(60) { high += 1 }
            let slice = Array(segments[group])
            let asleep = slice.filter { asleepCodes.contains($0.code) }
            return Session(
                source: source, segments: slice, start: slice[0].start, end: slice[slice.count - 1].end,
                coverStart: segments[low].start, coverEnd: segments[high].end,
                asleep: asleep.reduce(0) { $0 + $1.duration },
                hasStages: asleep.contains { $0.code != 1 })
        }
    }

    /// Groups sessions from all sources whose asleep extents overlap.
    private static func clusters(_ sessions: [Session]) -> [[Session]] {
        let ordered = sessions.sorted { $0.start != $1.start ? $0.start < $1.start : $0.source < $1.source }
        var result: [[Session]] = []
        var clusterEnd = Date.distantPast
        for session in ordered {
            if !result.isEmpty, session.start < clusterEnd {
                result[result.count - 1].append(session)
                clusterEnd = max(clusterEnd, session.end)
            } else {
                result.append([session])
                clusterEnd = session.end
            }
        }
        return result
    }

    /// Takes the best source whole (staged data first, then most sleep), then lets the
    /// others fill only time it never described, such as after a watch battery died.
    private static func merge(_ cluster: [Session]) -> Episode? {
        let ranked = cluster.sorted {
            if $0.hasStages != $1.hasStages { return $0.hasStages }
            if $0.asleep != $1.asleep { return $0.asleep > $1.asleep }
            return $0.source < $1.source
        }
        var covered: [(start: Date, end: Date)] = []
        var merged: [Segment] = []
        for session in ranked {
            for segment in session.segments {
                var pieces = [segment]
                for range in covered {
                    pieces = pieces.flatMap { piece -> [Segment] in
                        guard piece.start < range.end, piece.end > range.start else { return [piece] }
                        var parts: [Segment] = []
                        if piece.start < range.start { parts.append(Segment(start: piece.start, end: range.start, code: piece.code)) }
                        if piece.end > range.end { parts.append(Segment(start: range.end, end: piece.end, code: piece.code)) }
                        return parts
                    }
                }
                merged += pieces
            }
            covered.append((session.coverStart, session.coverEnd))
        }
        merged.sort { $0.start < $1.start }
        guard let first = merged.firstIndex(where: { asleepCodes.contains($0.code) }),
              let last = merged.lastIndex(where: { asleepCodes.contains($0.code) }) else { return nil }
        var segments: [Segment] = []
        for segment in merged[first...last] {
            if let previous = segments.last, previous.code == segment.code, previous.end == segment.start {
                segments[segments.count - 1].end = segment.end
            } else {
                segments.append(segment)
            }
        }
        return Episode(
            start: segments[0].start, end: segments[segments.count - 1].end, segments: segments,
            asleep: segments.filter { asleepCodes.contains($0.code) }.reduce(0) { $0 + $1.duration })
    }
}
