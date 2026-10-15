import Testing
import Foundation
@testable import Pulsewire

struct HRVStrainTests {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = .gmt
        return result
    }

    func reading(_ value: Double, daysAgo: Int = 0, metric: HealthMetric = .heartRateVariabilityRMSSD,
                 source: String = "synthetic.watch") -> HRVReading {
        HRVReading(id: UUID(), metric: metric, date: now.addingTimeInterval(-600 - Double(daysAgo) * 86_400),
            milliseconds: value, source: source)
    }

    func baseline(metric: HealthMetric = .heartRateVariabilityRMSSD) -> [HRVReading] {
        [30.0, 35, 40, 45, 50, 55, 60].enumerated().map { reading($0.element, daysAgo: $0.offset + 1, metric: metric) }
    }

    @Test(arguments: [(20.0, 100), (45.0, 50), (100.0, 0)])
    func empiricalRankAndNeutralTies(value: Double, expected: Int) throws {
        let result = HRVStrain.calculate(baseline() + [reading(value)], now: now, calendar: calendar)
        guard case .ready(let estimate) = result else { Issue.record("Expected a calibrated estimate"); return }
        #expect(estimate.score == expected)
        #expect(estimate.baselineDays == 7)
        #expect(estimate.expiresAt == estimate.date.addingTimeInterval(90 * 60))
    }

    @Test func sevenDistinctPriorDaysRequired() {
        let repeated = (0..<30).map { _ in reading(40, daysAgo: 1) }
        let result = HRVStrain.calculate(repeated + [reading(30)], now: now, calendar: calendar)
        guard case .calibrating(let days) = result else { Issue.record("Repeated readings are not separate baseline days"); return }
        #expect(days == 1)
    }

    @Test func eachDayHasEqualWeightAndTimeOfDayMatters() {
        let extra = (0..<100).map { _ in reading(30, daysAgo: 1) }
        let result = HRVStrain.calculate(baseline() + extra + [reading(45)], now: now, calendar: calendar)
        guard case .ready(let estimate) = result else { Issue.record("Expected a calibrated estimate"); return }
        #expect(estimate.score == 50)
        let wrongTime = baseline().map {
            HRVReading(id: $0.id, metric: $0.metric, date: $0.date.addingTimeInterval(-4 * 3600), milliseconds: $0.milliseconds, source: $0.source)
        }
        let unmatched = HRVStrain.calculate(wrongTime + [reading(45)], now: now, calendar: calendar)
        guard case .calibrating(let days) = unmatched else { Issue.record("Different times must not populate this baseline"); return }
        #expect(days == 0)
    }

    @Test func staleFutureAndInvalidReadingsDoNotProduceScores() {
        let samples = baseline() + [reading(30)]
        let stale = HRVStrain.calculate(samples, now: now.addingTimeInterval(90 * 60), calendar: calendar)
        guard case .noRecentData = stale else { Issue.record("Stale data must not produce a current score"); return }
        let future = HRVReading(id: UUID(), metric: .heartRateVariabilityRMSSD, date: now.addingTimeInterval(6 * 60), milliseconds: 30, source: "synthetic.watch")
        let result = HRVStrain.calculate(baseline() + [future, reading(.nan), reading(0), reading(-1)], now: now, calendar: calendar)
        guard case .noRecentData = result else { Issue.record("Invalid data must not produce a score"); return }
    }

    @Test func sourcesAndHRVMetricsStaySeparateWithCalibratedSDNNFallback() {
        let differentSource = HRVStrain.calculate(baseline() + [reading(20, source: "another.synthetic.watch")], now: now, calendar: calendar)
        guard case .calibrating(let days) = differentSource else { Issue.record("Sources must have independent baselines"); return }
        #expect(days == 0)
        let sdnn = reading(45, metric: .heartRateVariability)
        let result = HRVStrain.calculate(baseline(metric: .heartRateVariability) + [sdnn, reading(20)], now: now, calendar: calendar)
        guard case .ready(let estimate) = result else { Issue.record("Expected SDNN fallback"); return }
        #expect(estimate.metric == .heartRateVariability)
        #expect(estimate.sampleID == sdnn.id)
    }
}
