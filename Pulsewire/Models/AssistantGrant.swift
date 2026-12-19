import Foundation

/// The scope of an assistant is independent of the HealthKit and upload selections.
struct AssistantGrant: Decodable, Identifiable, Sendable {
    let id: String
    let version: Int
    let clientId: String
    let name: String
    let kind: String
    let redirectHost: String?
    let permissions: AssistantPermissions
    let once: Bool
    let createdAt: Double
    let expiresAt: Double?
    let lastUsedAt: Double?
    let subscriptions: Int

    static func date(_ milliseconds: Double) -> String {
        Date(timeIntervalSince1970: milliseconds / 1000).formatted(date: .abbreviated, time: .shortened)
    }

    func canShorten(to days: Int, now: Date = Date()) -> Bool {
        guard [7, 30].contains(days), !once else { return false }
        guard let expiresAt else { return true }
        // Omit an option if the current expiry is too close to that deadline.
        return expiresAt > (now.timeIntervalSince1970 + Double(days) * 86_400 + 60) * 1000
    }

    var expiry: String {
        guard let expiresAt else { return "Until revoked" }
        return once ? "One read by " + Self.date(expiresAt) : Self.date(expiresAt)
    }
}

enum AssistantDuration: String, CaseIterable, Codable, Sendable {
    case once, week, month, ongoing

    var label: String {
        switch self {
        case .once: "One score read"
        case .week: "7 days"
        case .month: "30 days"
        case .ongoing: "Until revoked"
        }
    }
}

enum AssistantPermissions: Codable, Equatable, Sendable {
    case full
    case custom(Selection)

    enum Score: String, CaseIterable, Codable, Sendable {
        case energy, stress, readiness, sleepRegularity, sleepingHeartRate, trainingLoadRatio

        var title: String {
            switch self {
            case .energy: "Energy"
            case .stress: "Stress"
            case .readiness: "Readiness"
            case .sleepRegularity: "Sleep regularity"
            case .sleepingHeartRate: "Sleeping heart rate"
            case .trainingLoadRatio: "Training load ratio"
            }
        }

        static let current: [Score] = [.energy, .stress]
    }

    enum Summary: String, CaseIterable, Codable, Sendable {
        case sleep, heart, vitals, activity

        var title: String {
            switch self {
            case .sleep: "Sleep duration"
            case .heart: "Heart rate, variability and recovery"
            case .vitals: "Temperature, breathing and oxygen"
            case .activity: "Activity, workouts and fitness"
            }
        }
    }

    struct Selection: Codable, Equatable, Sendable {
        var current: Set<Score> = []
        var trends: Set<Score> = []
        var trendDays = 7
        var summaries: Set<Summary> = []
        var summaryDays = 7
        var readings: Set<HealthMetric> = []
        var readingDays = 0
        var noteDays = 0
        var writeNotes = false
        var eventMetrics: Set<HealthMetric> = []
        var wellnessEvents = false
        var eventOrigin: String?

        var hasEvents: Bool { !eventMetrics.isEmpty || wellnessEvents }
        var hasHistoryOrActions: Bool {
            !trends.isEmpty || !summaries.isEmpty || !readings.isEmpty || noteDays > 0 || writeNotes || hasEvents
        }
        var scoresOnly: Bool { !current.isEmpty && !hasHistoryOrActions }

        func isValid(origins: [String]) -> Bool {
            (!current.isEmpty || hasHistoryOrActions) && current.isSubset(of: Score.current)
                && [7, 30].contains(trendDays) && [7, 30].contains(summaryDays)
                && [0, 7, 30].contains(readingDays) && [0, 7, 30].contains(noteDays)
                && (hasEvents ? eventOrigin.map(origins.contains) == true : eventOrigin == nil)
        }

        func isSubset(of old: Self) -> Bool {
            current.isSubset(of: old.current)
                && trends.isSubset(of: old.trends) && (trends.isEmpty || trendDays <= old.trendDays)
                && summaries.isSubset(of: old.summaries) && (summaries.isEmpty || summaryDays <= old.summaryDays)
                && readings.isSubset(of: old.readings) && (readings.isEmpty || readingDays == old.readingDays
                    || (readingDays > 0 && readingDays < old.readingDays))
                && noteDays <= old.noteDays && (!writeNotes || old.writeNotes)
                && eventMetrics.isSubset(of: old.eventMetrics) && (!wellnessEvents || old.wellnessEvents)
                && (!hasEvents || eventOrigin == old.eventOrigin)
        }
    }

    private enum CodingKeys: CodingKey { case mode }
    private enum Mode: String, Codable { case full, custom }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Mode.self, forKey: .mode) {
        case .full: self = .full
        case .custom: self = .custom(try Selection(from: decoder))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .full:
            try container.encode(Mode.full, forKey: .mode)
        case .custom(let selection):
            try container.encode(Mode.custom, forKey: .mode)
            try selection.encode(to: encoder)
        }
    }

    var selection: Selection? {
        if case .custom(let chosen) = self { return chosen }
        return nil
    }

    var summary: String {
        guard let chosen = selection else { return "Full access" }
        var parts = Score.current.filter(chosen.current.contains).map(\.title)
        if !chosen.trends.isEmpty { parts.append("Trends") }
        if !chosen.summaries.isEmpty { parts.append("Daily summaries") }
        if !chosen.readings.isEmpty { parts.append("Readings") }
        if chosen.noteDays > 0 { parts.append("Read notes") }
        if chosen.writeNotes { parts.append("Add notes") }
        if chosen.hasEvents { parts.append("Events") }
        return parts.joined(separator: " · ")
    }
}
