import Foundation
import Observation

/// One local calendar day of journaling. `habits` holds only habits the user explicitly answered;
/// a habit missing from the dictionary was not logged that day.
struct JournalEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
    static let moodRange = 1...5

    /// Start of the entry's local day.
    let date: Date
    var mood: Int?
    var habits: [String: Bool]
    var note: String

    var id: Date { date }

    var isEmpty: Bool {
        mood == nil && habits.isEmpty && note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    init(date: Date, mood: Int? = nil, habits: [String: Bool] = [:], note: String = "") {
        self.date = Self.dayCalendar.startOfDay(for: date)
        self.mood = mood
        self.habits = habits
        self.note = note
    }

    /// Checks mood range and habit names, returning the entry with trimmed habit names.
    func validated() throws -> JournalEntry {
        if let mood, !Self.moodRange.contains(mood) { throw JournalError.invalidMood(mood) }
        var trimmed: [String: Bool] = [:]
        for (name, value) in habits {
            let key = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { throw JournalError.emptyHabitName }
            guard trimmed.updateValue(value, forKey: key) == nil else { throw JournalError.duplicateHabitName(key) }
        }
        var entry = self
        entry.habits = trimmed
        return entry
    }

    // Days are stored as "yyyy-MM-dd" so an entry stays on the same local day after a time zone change.
    private enum CodingKeys: String, CodingKey { case day, mood, habits, note }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let day = try container.decode(String.self, forKey: .day)
        guard let date = Self.date(fromDay: day) else {
            throw DecodingError.dataCorruptedError(forKey: .day, in: container, debugDescription: "Invalid day \(day)")
        }
        let mood = try container.decodeIfPresent(Int.self, forKey: .mood)
        if let mood, !Self.moodRange.contains(mood) {
            throw DecodingError.dataCorruptedError(forKey: .mood, in: container, debugDescription: "Mood \(mood) out of range")
        }
        self.init(date: date, mood: mood,
                  habits: try container.decode([String: Bool].self, forKey: .habits),
                  note: try container.decode(String.self, forKey: .note))
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.day(from: date), forKey: .day)
        try container.encodeIfPresent(mood, forKey: .mood)
        try container.encode(habits, forKey: .habits)
        try container.encode(note, forKey: .note)
    }

    private static var dayCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    private static func day(from date: Date) -> String {
        let parts = dayCalendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private static func date(fromDay day: String) -> Date? {
        let parts = day.split(separator: "-", omittingEmptySubsequences: false).compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        let components = DateComponents(year: parts[0], month: parts[1], day: parts[2])
        let calendar = dayCalendar
        guard let date = calendar.date(from: components) else { return nil }
        // Reject rolled-over dates such as 2026-02-30.
        let check = calendar.dateComponents([.year, .month, .day], from: date)
        guard check.year == parts[0], check.month == parts[1], check.day == parts[2] else { return nil }
        return date
    }
}

enum JournalError: LocalizedError, Equatable, Sendable {
    case invalidMood(Int)
    case emptyHabitName
    case duplicateHabitName(String)
    case locked
    case unreadable

    var errorDescription: String? {
        switch self {
        case .invalidMood: "Mood must be between 1 and 5."
        case .emptyHabitName: "Habit names can't be empty."
        case .duplicateHabitName(let name): "The habit \"\(name)\" appears more than once."
        case .locked: "Your journal is protected while the device is locked. Unlock to view or edit it."
        case .unreadable: "Your journal couldn't be read. Nothing was changed; you can try again or erase the journal."
        }
    }
}

/// Journal persistence. Data stays on this device: the file uses complete data protection
/// (unreadable while the device is locked) and is excluded from backups. When the file can't be read,
/// writes are refused so a locked or damaged file is never overwritten with partial data.
@MainActor
@Observable
final class JournalStore {
    /// Newest first, one entry per local day.
    private(set) var entries: [JournalEntry] = []
    var errorMessage: String?
    /// False after a failed load; saves and deletes throw until `reload()` succeeds or `removeAll()` runs.
    private(set) var isAvailable = false

    /// Habit names seen in any entry, sorted for display.
    var knownHabits: [String] {
        Set(entries.flatMap(\.habits.keys)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    @ObservationIgnored private let file: URL
    @ObservationIgnored private var loadFailure: JournalError?

    private struct Archive: Codable {
        static let currentVersion = 1
        var version: Int
        var entries: [JournalEntry]
    }

    init(file: URL = URL.applicationSupportDirectory.appending(path: "Journal/journal.json")) {
        self.file = file
        reload()
    }

    func entry(on date: Date) -> JournalEntry? {
        let day = JournalEntry(date: date).date
        return entries.first { $0.date == day }
    }

    func reload() {
        do {
            entries = try load()
            isAvailable = true
            loadFailure = nil
            errorMessage = nil
        } catch {
            let failure: JournalError = Self.isProtectedDataError(error) ? .locked : .unreadable
            entries = []
            isAvailable = false
            loadFailure = failure
            errorMessage = failure.errorDescription
        }
    }

    /// Inserts or replaces the entry for its day. Saving an empty entry deletes that day.
    func save(_ entry: JournalEntry) throws {
        let entry = try entry.validated()
        var next = entries.filter { $0.date != entry.date }
        if !entry.isEmpty { next.append(entry) }
        try write(next)
    }

    func delete(on date: Date) throws {
        let day = JournalEntry(date: date).date
        guard entries.contains(where: { $0.date == day }) else {
            try ensureAvailable()
            return
        }
        try write(entries.filter { $0.date != day })
    }

    /// Erases the journal file, including one that couldn't be read.
    func removeAll() throws {
        do {
            try FileManager.default.removeItem(at: file)
        } catch CocoaError.fileNoSuchFile {
            // Already gone.
        }
        entries = []
        isAvailable = true
        loadFailure = nil
        errorMessage = nil
    }

    private func load() throws -> [JournalEntry] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let archive = try JSONDecoder().decode(Archive.self, from: Data(contentsOf: file))
        guard archive.version == Archive.currentVersion else { throw JournalError.unreadable }
        guard Set(archive.entries.map(\.date)).count == archive.entries.count else { throw JournalError.unreadable }
        return Self.sorted(archive.entries)
    }

    private func ensureAvailable() throws {
        guard isAvailable else { throw loadFailure ?? JournalError.unreadable }
    }

    private func write(_ next: [JournalEntry]) throws {
        try ensureAvailable()
        let sorted = Self.sorted(next)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(Archive(version: Archive.currentVersion, entries: sorted))

        var directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        var resource = URLResourceValues()
        resource.isExcludedFromBackup = true
        try directory.setResourceValues(resource)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        var written = file
        try written.setResourceValues(resource)
        entries = sorted
    }

    private static func sorted(_ entries: [JournalEntry]) -> [JournalEntry] {
        entries.sorted { $0.date > $1.date }
    }

    /// Reads of a `.complete` protected file fail with a permission error while the device is locked.
    private static func isProtectedDataError(_ error: any Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == NSFileReadNoPermissionError { return true }
        if error.domain == NSPOSIXErrorDomain, error.code == Int(EPERM) || error.code == Int(EACCES) { return true }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError { return isProtectedDataError(underlying) }
        return false
    }
}

/// How next-morning recovery differed after days a habit was logged yes versus no.
/// An association only, not evidence that the habit caused the difference.
struct HabitAssociation: Codable, Equatable, Hashable, Identifiable, Sendable {
    let habit: String
    let yesCount: Int
    let noCount: Int
    /// Mean next-day recovery after "yes" days minus mean after "no" days, in recovery points.
    let difference: Double

    var id: String { habit }
}

enum JournalAnalytics {
    /// Each side needs at least this many paired days before a habit is reported.
    static let minimumDaysPerGroup = 5
    static let recoveryRange = 0...100

    /// Pairs each explicit habit answer on day D with recovery on D+1 only. Days without an answer for the
    /// habit, without next-day recovery, or with recovery outside 0...100 are left out. Sorted by the size of
    /// the difference, largest first.
    static func associations(entries: [JournalEntry], recovery: [Date: Int], calendar: Calendar) -> [HabitAssociation] {
        var scores: [Date: Int] = [:]
        for (date, value) in recovery where recoveryRange.contains(value) {
            scores[calendar.startOfDay(for: date)] = value
        }

        var byDay: [Date: JournalEntry] = [:]
        for entry in entries { byDay[calendar.startOfDay(for: entry.date)] = entry }

        var groups: [String: (yes: [Int], no: [Int])] = [:]
        for (day, entry) in byDay {
            guard let next = calendar.date(byAdding: .day, value: 1, to: day),
                  let score = scores[calendar.startOfDay(for: next)] else { continue }
            for (habit, done) in entry.habits {
                if done { groups[habit, default: ([], [])].yes.append(score) }
                else { groups[habit, default: ([], [])].no.append(score) }
            }
        }

        return groups.compactMap { habit, group in
            guard group.yes.count >= minimumDaysPerGroup, group.no.count >= minimumDaysPerGroup else { return nil }
            return HabitAssociation(habit: habit, yesCount: group.yes.count, noCount: group.no.count,
                                    difference: mean(group.yes) - mean(group.no))
        }
        .sorted { abs($0.difference) != abs($1.difference) ? abs($0.difference) > abs($1.difference) : $0.habit < $1.habit }
    }

    private static func mean(_ values: [Int]) -> Double {
        Double(values.reduce(0, +)) / Double(values.count)
    }
}
