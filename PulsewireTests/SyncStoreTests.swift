import Testing
import HealthKit
@testable import Pulsewire

@MainActor
struct SyncStoreTests {
    @Test func anchorsAdvanceOnlyAfterAcknowledgementAndSurviveRelaunch() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "state.json")
        let store = try SyncStore(file: file)
        #expect(try store.anchor(for: "Steps") == nil)
        let anchor = HKQueryAnchor(fromValue: 42)
        let bytes = try SyncStore.archive(anchor)
        let endpoint = try #require(URL(string: "https://example.invalid/health"))
        let pending = SyncStore.Pending(id: UUID(), endpoint: endpoint, metrics: ["Steps"], body: Data("{}".utf8), anchors: ["Steps": bytes])
        try store.enqueue(pending)
        let reopened = try SyncStore(file: file)
        #expect(reopened.pending?.id == pending.id)
        #expect(try reopened.anchor(for: "Steps") == nil)
        try reopened.acknowledge()
        let acknowledged = try SyncStore(file: file)
        #expect(acknowledged.pending == nil)
        #expect(try acknowledged.anchor(for: "Steps") == anchor)
        #expect(try acknowledged.anchor(for: "Heart Rate") == nil)
    }

    @Test func discardingUnsentDataDoesNotAdvanceAnchors() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "state.json")
        let store = try SyncStore(file: file)
        let endpoint = try #require(URL(string: "https://example.invalid/health"))
        try store.enqueue(.init(id: UUID(), endpoint: endpoint, metrics: ["Steps"], body: Data(), anchors: ["Steps": SyncStore.archive(HKQueryAnchor(fromValue: 5))]))
        try store.discardPending()
        #expect(try SyncStore(file: file).pending == nil)
        #expect(try store.anchor(for: "Steps") == nil)
    }

    @Test func corruptStateFailsWithoutOverwriting() throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let bytes = Data("corrupt".utf8)
        try bytes.write(to: file)
        #expect(throws: (any Error).self) { try SyncStore(file: file) }
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test func failedSavePreservesInMemoryState() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data().write(to: folder)
        let store = try SyncStore(file: folder.appending(path: "state.json"))
        let endpoint = try #require(URL(string: "https://example.invalid"))
        #expect(throws: (any Error).self) {
            try store.enqueue(.init(id: UUID(), endpoint: endpoint, metrics: [], body: Data(), anchors: [:]))
        }
        #expect(store.pending == nil)
    }

    @Test func destinationKeepsOwnAnchorsAndChangingItRestartsHistory() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "state.json")
        let first = try #require(URL(string: "https://example.invalid/first"))
        let second = try #require(URL(string: "https://example.invalid/second"))
        let store = try SyncStore(file: file)
        try store.prepare(for: first)
        let anchor = HKQueryAnchor(fromValue: 12)
        try store.enqueue(.init(id: UUID(), endpoint: first, metrics: ["Steps"], body: Data(),
            anchors: ["Steps": SyncStore.archive(anchor)]))
        try store.acknowledge()
        try store.prepare(for: first)
        #expect(try store.anchor(for: "Steps") == anchor)
        let reopened = try SyncStore(file: file)
        try reopened.prepare(for: second)
        #expect(try reopened.anchor(for: "Steps") == nil)
        #expect(reopened.pending == nil)
        #expect(try SyncStore(file: file).anchor(for: "Steps") == nil)
    }
}

extension SyncStoreTests {
    @Test func retriesRequireEveryDisclosedMetricIncludingLegacySelectionMetadata() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "state.json")
        let endpoint = try #require(URL(string: "https://receiver.example/health"))
        let store = try SyncStore(file: file)
        try store.prepare(for: endpoint)
        let fixture = WellnessEstimatesTests()
        let timestamp = fixture.now.ISO8601Format()
        let sample = fixture.sample(.heartRate, 87)
        let payloads: [SyncPayload] = [
            .init(deviceTimezone: "UTC", syncTimestamp: timestamp, samples: [], enabledMetrics: ["Steps", "Heart Rate"]),
            .init(deviceTimezone: "UTC", syncTimestamp: timestamp, samples: [sample]),
            .init(deviceTimezone: "UTC", syncTimestamp: timestamp, samples: [], estimates: fixture.calculate(fixture.history())),
            .init(deviceTimezone: "UTC", syncTimestamp: timestamp, samples: [], deletedSamples: [.init(id: UUID(), type: "Heart Rate")])
        ]
        for payload in payloads {
            try store.enqueue(.init(id: UUID(), endpoint: endpoint, metrics: ["Steps"], body: JSONEncoder().encode(payload),
                                    anchors: ["Steps": SyncStore.archive(HKQueryAnchor(fromValue: 3))]))
            #expect(try store.payloadForRetry(to: endpoint, selected: ["Steps"]) == nil)
            #expect(try SyncStore(file: file).pending == nil)
            #expect(try store.anchor(for: "Steps") == nil)
        }
        let approved = SyncPayload(deviceTimezone: "UTC", syncTimestamp: timestamp, samples: [sample],
                                   enabledMetrics: ["Steps", "Heart Rate"])
        try store.enqueue(.init(id: UUID(), endpoint: endpoint, metrics: ["Heart Rate"],
                                body: JSONEncoder().encode(approved), anchors: [:]))
        #expect(try store.payloadForRetry(to: endpoint, selected: ["Heart Rate", "Steps"])?.samples.count == 1)
        #expect(store.pending != nil)
    }
}
