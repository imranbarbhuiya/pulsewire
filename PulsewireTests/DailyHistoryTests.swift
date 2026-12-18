import Foundation
import Testing
@testable import Pulsewire

struct DailyHistoryTests {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    @Test func sampleExercisesTheSameReportPipelineAndSurvivesCaching() throws {
        let report = DailyHistory.sample(now: now)
        let data = try JSONEncoder().encode(report)
        let decoded = try JSONDecoder().decode(WellnessReport.self, from: data)
        let history = try #require(decoded.history)
        #expect(history == report.history)
        #expect(history.nights.count == 60)
        #expect(history.day(history.asOf)?.score != nil)
        #expect(history.night(history.asOf)?.minutes == 440)
        #expect(history.activity(history.asOf)?.strain != nil)
        #expect(history.target(history.asOf) != nil)
        #expect(history.points(.sleep, ending: history.asOf, days: 28).count == 28)
        #expect(history.points(.vital(.heartRateVariabilityRMSSD), ending: history.asOf, days: 7).count == 7)
        #expect(history.activity(history.asOf)?.workouts.first?.activityType == 37)
        #expect(report.snapshot.energy != nil)
        #expect(report.snapshot.stress != nil)
        let snapshot = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(report.snapshot)) as? [String: Any])
        #expect(snapshot["history"] == nil)
    }

    @Test func removedReadingsDisappearAndMissingDaysStayMissing() throws {
        let sample = WellnessCalculator.Reading(metric: .steps, date: now, end: now, value: 49, source: "test", motion: nil)
        let report = DailyHistory.report(readings: [sample], now: now, goal: 8)
        let history = try #require(report.history)
        #expect(history.points(.steps, ending: now, days: 7).map(\.value) == [49])
        #expect(history.day(now)?.score == nil)
        #expect(history.activity(now)?.strain == nil)
        #expect(history.latest[HealthMetric.steps.rawValue] == now)
        let refreshed = try #require(DailyHistory.report(readings: [], now: now, goal: 8).history)
        #expect(refreshed.points(.steps, ending: now, days: 7).isEmpty)
        #expect(refreshed.latest.isEmpty)
    }

    @Test func unfinishedNightDoesNotPublishAPerformanceScore() throws {
        let sleep = WellnessCalculator.Reading(metric: .sleepAnalysis, date: now.addingTimeInterval(-4 * 3600),
            end: now.addingTimeInterval(3600), value: 3, source: "test", motion: nil)
        let history = try #require(DailyHistory.report(readings: [sleep], now: now, goal: 8).history)
        #expect(history.nights.isEmpty)
        #expect(history.day(now)?.score == nil)
    }

    @Test func legacyReportsStillDecode() throws {
        let old = WellnessReport.example()
        let data = try JSONEncoder().encode(old)
        let decoded = try JSONDecoder().decode(WellnessReport.self, from: data)
        #expect(decoded.history == nil)
        #expect(decoded.snapshot == old.snapshot)
    }

    @Test func summaryExpiresAtLocalMidnightAndHasOnlyScoreFields() throws {
        let day = try #require(Calendar.current.dateInterval(of: .day, for: now))
        let summary = DaySummary(date: now, sleep: 91, recovery: 72, strain: 7.1)
        #expect(summary.isCurrent(at: now))
        #expect(!summary.isCurrent(at: now.addingTimeInterval(-1)))
        #expect(!summary.isCurrent(at: day.end))
        let data = try JSONEncoder().encode(summary)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["date", "sleep", "recovery", "strain"])
    }
}
