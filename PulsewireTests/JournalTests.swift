import Foundation
import Testing
@testable import Pulsewire

@MainActor
struct JournalTests {
    private func temporaryFile() -> (folder: URL, file: URL) {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        return (folder, folder.appending(path: "Journal/journal.json"))
    }

    private func day(_ offset: Int, from base: Date = Date(timeIntervalSince1970: 1_780_000_000)) -> Date {
        let calendar = Calendar.current
        return calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: base))!
    }

    // MARK: Entry

    @Test func entryNormalizesToLocalDayAndRoundTrips() throws {
        let noon = Calendar.current.date(byAdding: .hour, value: 13, to: day(0))!
        let entry = JournalEntry(date: noon, mood: 4, habits: ["Alcohol": false, "Walk": true], note: "Felt good")
        #expect(entry.date == day(0))
        let decoded = try JSONDecoder().decode(JournalEntry.self, from: JSONEncoder().encode(entry))
        #expect(decoded == entry)
    }

    @Test func decodingRejectsOutOfRangeMoodAndInvalidDays() {
        let badMood = Data(#"{"day":"2026-12-18","mood":9,"habits":{},"note":""}"#.utf8)
        let badDay = Data(#"{"day":"2026-02-30","habits":{},"note":""}"#.utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(JournalEntry.self, from: badMood) }
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(JournalEntry.self, from: badDay) }
    }

    // MARK: Store

    @Test func savedEntriesSurviveRelaunchNewestFirstAndReplaceSameDay() throws {
        let (folder, file) = temporaryFile()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = JournalStore(file: file)
        #expect(store.entries.isEmpty)
        #expect(store.isAvailable)
        try store.save(JournalEntry(date: day(0), mood: 2, habits: ["Walk": false], note: "first"))
        try store.save(JournalEntry(date: day(1), mood: 3))
        try store.save(JournalEntry(date: day(0).addingTimeInterval(3600), mood: 5, habits: [" Walk ": true], note: "edited"))

        let reopened = JournalStore(file: file)
        #expect(reopened.errorMessage == nil)
        #expect(reopened.entries.map(\.date) == [day(1), day(0)])
        #expect(reopened.entry(on: day(0)) == JournalEntry(date: day(0), mood: 5, habits: ["Walk": true], note: "edited"))
        #expect(reopened.knownHabits == ["Walk"])
    }

    @Test func fileIsExcludedFromBackup() throws {
        let (folder, file) = temporaryFile()
        defer { try? FileManager.default.removeItem(at: folder) }
        try JournalStore(file: file).save(JournalEntry(date: day(0), mood: 3))
        #expect(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #expect(try file.deletingLastPathComponent().resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    @Test func invalidEntriesThrowWithoutChangingState() throws {
        let (folder, file) = temporaryFile()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = JournalStore(file: file)
        #expect(throws: JournalError.invalidMood(6)) { try store.save(JournalEntry(date: day(0), mood: 6)) }
        #expect(throws: JournalError.invalidMood(0)) { try store.save(JournalEntry(date: day(0), mood: 0)) }
        #expect(throws: JournalError.emptyHabitName) { try store.save(JournalEntry(date: day(0), habits: ["  ": true])) }
        #expect(throws: JournalError.duplicateHabitName("Walk")) {
            try store.save(JournalEntry(date: day(0), habits: ["Walk": true, "Walk ": false]))
        }
        #expect(store.entries.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func deleteAndEmptySaveRemoveTheDay() throws {
        let (folder, file) = temporaryFile()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = JournalStore(file: file)
        try store.save(JournalEntry(date: day(0), mood: 3))
        try store.save(JournalEntry(date: day(1), mood: 4))
        try store.delete(on: day(0).addingTimeInterval(7200))
        try store.save(JournalEntry(date: day(1), note: "   "))
        try store.delete(on: day(5))
        #expect(store.entries.isEmpty)
        #expect(JournalStore(file: file).entries.isEmpty)
    }

    @Test func removeAllErasesTheFile() throws {
        let (folder, file) = temporaryFile()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = JournalStore(file: file)
        try store.save(JournalEntry(date: day(0), mood: 3))
        try store.removeAll()
        #expect(store.entries.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        try store.removeAll()
    }

    @Test func corruptFileIsReportedNeverOverwrittenAndCanBeErased() throws {
        let (folder, file) = temporaryFile()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bytes = Data("not json".utf8)
        try bytes.write(to: file)

        let store = JournalStore(file: file)
        #expect(store.entries.isEmpty)
        #expect(!store.isAvailable)
        #expect(store.errorMessage == JournalError.unreadable.errorDescription)
        #expect(throws: JournalError.unreadable) { try store.save(JournalEntry(date: day(0), mood: 3)) }
        #expect(throws: JournalError.unreadable) { try store.delete(on: day(0)) }
        #expect(try Data(contentsOf: file) == bytes)

        try store.removeAll()
        #expect(store.errorMessage == nil)
        try store.save(JournalEntry(date: day(0), mood: 3))
        #expect(JournalStore(file: file).entries.count == 1)
    }

    @Test func unknownVersionAndDuplicateDaysAreUnreadable() throws {
        for json in [#"{"version":2,"entries":[]}"#,
                     #"{"version":1,"entries":[{"day":"2026-12-18","habits":{},"note":"a"},{"day":"2026-12-18","habits":{},"note":"b"}]}"#] {
            let (folder, file) = temporaryFile()
            defer { try? FileManager.default.removeItem(at: folder) }
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(json.utf8).write(to: file)
            let store = JournalStore(file: file)
            #expect(!store.isAvailable)
            #expect(store.errorMessage == JournalError.unreadable.errorDescription)
        }
    }

    @Test func unreadableFileIsTreatedAsLockedUntilReloadSucceeds() throws {
        let (folder, file) = temporaryFile()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            try? FileManager.default.removeItem(at: folder)
        }
        let entry = JournalEntry(date: day(0), mood: 4, habits: ["Walk": true], note: "")
        try JournalStore(file: file).save(entry)
        let bytes = try Data(contentsOf: file)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)

        let store = JournalStore(file: file)
        #expect(store.entries.isEmpty)
        #expect(store.errorMessage == JournalError.locked.errorDescription)
        #expect(throws: JournalError.locked) { try store.save(JournalEntry(date: day(1), mood: 2)) }

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(try Data(contentsOf: file) == bytes)
        store.reload()
        #expect(store.errorMessage == nil)
        #expect(store.entries == [entry])
    }

    @Test func failedWriteKeepsInMemoryEntries() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data().write(to: folder)
        let store = JournalStore(file: folder.appending(path: "journal.json"))
        #expect(throws: (any Error).self) { try store.save(JournalEntry(date: day(0), mood: 3)) }
        #expect(store.entries.isEmpty)
    }

    // MARK: Analytics

    private func entries(_ habit: String, _ values: [Bool?], from start: Int = 0) -> [JournalEntry] {
        values.enumerated().map { index, value in
            JournalEntry(date: day(start + index), habits: value.map { [habit: $0] } ?? [:])
        }
    }

    @Test func associatesHabitWithNextDayRecoveryOnly() {
        let log = entries("Late meal", [true, true, true, true, true, false, false, false, false, false])
        var recovery: [Date: Int] = [:]
        for offset in 0...10 { recovery[day(offset)] = offset <= 5 ? 50 : 80 }
        // Pairing with same-day scores would give -24; only D+1 counts.
        let result = JournalAnalytics.associations(entries: log, recovery: recovery, calendar: .current)
        #expect(result == [HabitAssociation(habit: "Late meal", yesCount: 5, noCount: 5, difference: -30)])
    }

    @Test func excludesMissingRecoveryUnloggedDaysAndThinData() {
        var log = entries("Walk", [true, true, true, true, true, true, false, false, false, false, false, false, nil])
        log += entries("Sauna", [true, true, true, true, true, false, false, false, false], from: 20)
        var recovery: [Date: Int] = [:]
        for offset in 1...6 { recovery[day(offset)] = 80 }
        for offset in 7...12 { recovery[day(offset)] = 70 }
        recovery[day(2)] = nil       // Walk "yes" on day 1 has no next-morning score.
        recovery[day(7)] = 400       // Out of range, so Walk "no" on day 6 is dropped.
        recovery[day(13)] = 10       // Follows a day where Walk wasn't logged.
        for offset in 21...29 { recovery[day(offset)] = 60 }

        let result = JournalAnalytics.associations(entries: log, recovery: recovery, calendar: .current)
        // Sauna has only 4 "no" days, below the threshold.
        #expect(result == [HabitAssociation(habit: "Walk", yesCount: 5, noCount: 5, difference: 10)])
    }

    @Test func reportsMeanDifferenceAndSortsByMagnitudeThenName() {
        var log: [JournalEntry] = []
        var recovery: [Date: Int] = [:]
        for offset in 0..<12 {
            let yes = offset.isMultiple(of: 2)
            log.append(JournalEntry(date: day(offset), habits: ["Stretch": yes, "Caffeine late": !yes, "Read": offset % 4 < 2]))
            recovery[day(offset + 1)] = yes ? 72 + offset % 3 : 60
        }
        let result = JournalAnalytics.associations(entries: log, recovery: recovery, calendar: .current)
        // Stretch yes scores 72, 74, 73, 72, 74, 73 average 73 against 60. Read splits evenly, so 0.
        #expect(result == [
            HabitAssociation(habit: "Caffeine late", yesCount: 6, noCount: 6, difference: -13),
            HabitAssociation(habit: "Stretch", yesCount: 6, noCount: 6, difference: 13),
            HabitAssociation(habit: "Read", yesCount: 6, noCount: 6, difference: 0),
        ])
    }

    // Runs only where the local time zone observes daylight saving, since entries use the local day.
    @Test(.enabled(if: TimeZone.current.nextDaylightSavingTimeTransition != nil))
    func nextDayHandlesDaylightSavingTransitions() throws {
        let calendar = Calendar.current
        let transition = try #require(TimeZone.current.nextDaylightSavingTimeTransition)
        let start = try #require(calendar.date(byAdding: .day, value: -5, to: calendar.startOfDay(for: transition)))
        var log: [JournalEntry] = []
        var recovery: [Date: Int] = [:]
        for offset in 0..<10 {
            let date = try #require(calendar.date(byAdding: .day, value: offset, to: start))
            let next = try #require(calendar.date(byAdding: .day, value: offset + 1, to: start))
            log.append(JournalEntry(date: date, habits: ["Walk": offset < 5]))
            recovery[calendar.startOfDay(for: next)] = offset < 5 ? 80 : 70
        }
        let result = JournalAnalytics.associations(entries: log, recovery: recovery, calendar: calendar)
        #expect(result == [HabitAssociation(habit: "Walk", yesCount: 5, noCount: 5, difference: 10)])
    }
}
