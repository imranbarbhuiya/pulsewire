import Foundation
import HealthKit

@MainActor
final class SyncStore {
    struct Pending: Codable {
        let id: UUID
        let endpoint: URL
        let metrics: Set<String>
        let body: Data
        let anchors: [String: Data]
    }

    private struct State: Codable {
        var endpoint: URL?
        var anchors: [String: Data] = [:]
        var pending: Pending?
    }

    private let file: URL
    private var state: State
    var pending: Pending? { state.pending }

    init(file: URL) throws {
        self.file = file
        if FileManager.default.fileExists(atPath: file.path) {
            state = try JSONDecoder().decode(State.self, from: Data(contentsOf: file))
        } else {
            state = State()
        }
    }

    func prepare(for endpoint: URL) throws {
        guard state.endpoint != endpoint else { return }
        var next = State()
        next.endpoint = endpoint
        try save(next)
    }

    /// Older partial batches tracked only the metrics with buffered samples, even though
    /// their payloads also named the full selection. Recheck those fields before a retry.
    func payloadForRetry(to endpoint: URL, selected: Set<String>) throws -> SyncPayload? {
        guard let pending else { return nil }
        guard pending.endpoint.absoluteString == endpoint.absoluteString,
              pending.metrics.isSubset(of: selected) else {
            try discardPending()
            return nil
        }
        let payload = try JSONDecoder().decode(SyncPayload.self, from: pending.body)
        guard Set(payload.enabledMetrics ?? []).isSubset(of: selected),
              Set(payload.estimates?.inputMetrics ?? []).isSubset(of: selected),
              payload.samples.allSatisfy({ selected.contains($0.type) }),
              payload.deletedSamples.allSatisfy({ selected.contains($0.type) }) else {
            try discardPending()
            return nil
        }
        return payload
    }

    func anchor(for metric: String) throws -> HKQueryAnchor? {
        guard let data = state.anchors[metric] else { return nil }
        guard let anchor = try NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: data) else {
            throw CocoaError(.coderReadCorrupt)
        }
        return anchor
    }

    static func archive(_ anchor: HKQueryAnchor) throws -> Data {
        try NSKeyedArchiver.archivedData(withRootObject: anchor, requiringSecureCoding: true)
    }

    func enqueue(_ pending: Pending) throws {
        var next = state
        next.pending = pending
        try save(next)
    }

    func acknowledge() throws {
        guard let pending = state.pending else { return }
        var next = state
        next.anchors.merge(pending.anchors) { _, new in new }
        next.pending = nil
        try save(next)
    }

    func discardPending() throws {
        var next = state
        next.pending = nil
        try save(next)
    }

    private func save(_ next: State) throws {
        let directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var resource = URLResourceValues()
        resource.isExcludedFromBackup = true
        var excludedDirectory = directory
        try excludedDirectory.setResourceValues(resource)
        try JSONEncoder().encode(next).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        state = next
    }
}
