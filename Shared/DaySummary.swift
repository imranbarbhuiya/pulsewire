import Foundation

/// A deliberately small payload for the paired watch and widget. No readings, notes or identifiers.
struct DaySummary: Codable, Equatable, Sendable {
    let date: Date
    let sleep: Int?
    let recovery: Int?
    let strain: Double?

    func isCurrent(at time: Date, calendar: Calendar = .current) -> Bool {
        date <= time && calendar.isDate(date, inSameDayAs: time)
    }

    var scores: [String] {
        [sleep.map { "\($0)%" } ?? "—", recovery.map { "\($0)%" } ?? "—",
         strain.map { $0.formatted(.number.precision(.fractionLength(1))) } ?? "—"]
    }

    #if os(iOS)
    static var file: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "PulsewireGroup") as? String else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appending(path: "daily-summary.json")
    }
    #endif
}
