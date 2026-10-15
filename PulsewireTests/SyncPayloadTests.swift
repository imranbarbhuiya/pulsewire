import XCTest
import HealthKit
@testable import Pulsewire

final class SyncPayloadTests: XCTestCase {
    func testPayloadSerialization() throws {
        let payload = SyncPayload(
            deviceTimezone: "America/Los_Angeles",
            syncTimestamp: "2024-01-15T10:30:00Z",
            dailySummaries: nil,
            samples: [
                SyncPayload.HealthSample(
                    type: "Heart Rate",
                    timestamp: "2024-01-15T10:00:00Z",
                    endTimestamp: nil,
                    value: 72.0,
                    unit: "count/min",
                    metadata: nil
                ),
                SyncPayload.HealthSample(
                    type: "Steps",
                    timestamp: "2024-01-15T09:00:00Z",
                    endTimestamp: "2024-01-15T10:00:00Z",
                    value: 1234.0,
                    unit: "count",
                    metadata: nil
                )
            ]
        )
        
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(payload)
        let json = String(data: data, encoding: .utf8)
        
        XCTAssertNotNil(json)
        XCTAssertTrue(json!.contains("\"version\" : 1"))
        XCTAssertTrue(json!.contains("\"deviceTimezone\" : \"America/Los_Angeles\""))
        XCTAssertTrue(json!.contains("\"type\" : \"Heart Rate\""))
        XCTAssertTrue(json!.contains("\"value\" : 72"))
    }
    
    func testPayloadDeserialization() throws {
        let jsonString = """
        {
          "version": 1,
          "deviceTimezone": "UTC",
          "syncTimestamp": "2024-01-15T10:30:00Z",
          "samples": [
            {
              "type": "Steps",
              "timestamp": "2024-01-15T09:00:00Z",
              "value": 5000.0,
              "unit": "count"
            }
          ]
        }
        """
        
        let data = jsonString.data(using: .utf8)!
        let decoder = JSONDecoder()
        let payload = try decoder.decode(SyncPayload.self, from: data)
        
        XCTAssertEqual(payload.version, 1)
        XCTAssertEqual(payload.deviceTimezone, "UTC")
        XCTAssertEqual(payload.samples.count, 1)
        XCTAssertEqual(payload.samples[0].type, "Steps")
        XCTAssertEqual(payload.samples[0].value, 5000.0)
    }
    
    func testDailySummarySerialization() throws {
        let summary = SyncPayload.DailySummary(
            date: "2024-01-15",
            metrics: [
                "Heart Rate": SyncPayload.MetricSummary(
                    type: "Heart Rate",
                    min: 60.0,
                    max: 120.0,
                    avg: 75.0,
                    sum: 7500.0,
                    count: 100
                )
            ]
        )
        
        let payload = SyncPayload(
            deviceTimezone: "UTC",
            syncTimestamp: "2024-01-15T23:59:59Z",
            dailySummaries: [summary],
            samples: []
        )
        
        let encoder = JSONEncoder()
        let data = try encoder.encode(payload)
        let json = String(data: data, encoding: .utf8)
        
        XCTAssertNotNil(json)
        XCTAssertTrue(json!.contains("\"date\":\"2024-01-15\""))
        XCTAssertTrue(json!.contains("\"min\":60"))
        XCTAssertTrue(json!.contains("\"avg\":75"))
    }
    
    func testEmptySamplesArray() throws {
        let payload = SyncPayload(
            deviceTimezone: "UTC",
            syncTimestamp: "2024-01-15T10:00:00Z",
            dailySummaries: nil,
            samples: []
        )
        
        let encoder = JSONEncoder()
        let data = try encoder.encode(payload)
        
        XCTAssertGreaterThan(data.count, 0)
    }
    
    func testSleepStageMetadata() throws {
        let sample = SyncPayload.HealthSample(
            type: "Sleep Analysis",
            timestamp: "2024-01-15T22:00:00Z",
            endTimestamp: "2024-01-15T23:00:00Z",
            value: 3.0,
            unit: nil,
            metadata: ["stage": "deep"]
        )
        
        let encoder = JSONEncoder()
        let data = try encoder.encode(sample)
        let json = String(data: data, encoding: .utf8)
        
        XCTAssertNotNil(json)
        XCTAssertTrue(json!.contains("\"stage\":\"deep\""))
    }
    
    func testWorkoutMetadata() throws {
        let sample = SyncPayload.HealthSample(
            type: "Workouts",
            timestamp: "2024-01-15T08:00:00Z",
            endTimestamp: "2024-01-15T08:30:00Z",
            value: 30.0,
            unit: "minutes",
            metadata: [
                "activityType": "running",
                "totalEnergyBurned": "250",
                "totalDistance": "5000.00"
            ]
        )
        
        let encoder = JSONEncoder()
        let data = try encoder.encode(sample)
        let json = String(data: data, encoding: .utf8)
        
        XCTAssertNotNil(json)
        XCTAssertTrue(json!.contains("\"activityType\":\"running\""))
        XCTAssertTrue(json!.contains("\"totalEnergyBurned\":\"250\""))
    }
}
