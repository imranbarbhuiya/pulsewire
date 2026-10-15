import Testing
import Foundation
import Synchronization
@testable import Pulsewire

private final class SlackProtocol: URLProtocol, @unchecked Sendable {
    struct Reply {
        let body: Data
        var status = 200
        var offline = false
    }
    struct State {
        var replies: [Reply] = []
        var requests: [URLRequest] = []
    }
    static let state = Mutex(State())
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let reply = Self.state.withLock { state in
            state.requests.append(request)
            return state.replies.isEmpty ? Reply(body: Data(), status: 500) : state.replies.removeFirst()
        }
        if reply.offline {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: nil, headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite(.serialized)
@MainActor
struct SlackSyncTests {
    private let fixture = HRVStrainTests()
    private var blank: SlackProfile { SlackProfile(text: "", emoji: "", expiresAt: 0) }
    private var success: SlackProtocol.Reply { .init(body: Data("{\"ok\":true}".utf8)) }

    private func profile(_ value: SlackProfile) throws -> SlackProtocol.Reply {
        struct Envelope: Encodable { let ok = true; let profile: SlackProfile }
        return .init(body: try JSONEncoder().encode(Envelope(profile: value)))
    }

    private func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SlackProtocol.self]
        return URLSession(configuration: config)
    }

    @Test func publishesOnlyFreshCalibratedDataAndDeduplicatesAcrossRelaunch() async throws {
        let name = "slack-test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let session = session()
        defer { session.invalidateAndCancel() }
        try SlackProtocol.state.withLock { $0 = .init(replies: [try profile(blank), success]) }
        let manager = SlackSyncManager(session: session, defaults: defaults, token: { "synthetic-slack-token" })
        let readings = fixture.baseline() + [fixture.reading(20)]
        try await manager.update(from: readings, now: fixture.now, calendar: fixture.calendar)
        #expect(manager.estimate?.score == 100)
        let reopened = SlackSyncManager(session: session, defaults: defaults, token: { "synthetic-slack-token" })
        try await reopened.update(from: readings, now: fixture.now, calendar: fixture.calendar)
        let requests = SlackProtocol.state.withLock { $0.requests }
        #expect(requests.map { $0.url?.lastPathComponent } == ["users.profile.get", "users.profile.set"])
        #expect(requests.allSatisfy { $0.url?.host == "slack.com" && $0.httpMethod == "POST" })
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic-slack-token" })
    }

    @Test func preservesActiveManualStatuses() async throws {
        let name = "slack-test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let session = session()
        defer { session.invalidateAndCancel() }
        let manual = SlackProfile(text: "Meeting", emoji: ":calendar:", expiresAt: 0)
        try SlackProtocol.state.withLock { $0 = .init(replies: [try profile(manual)]) }
        let manager = SlackSyncManager(session: session, defaults: defaults, token: { "synthetic" })
        try await manager.update(from: fixture.baseline() + [fixture.reading(20)], now: fixture.now, calendar: fixture.calendar)
        #expect(manager.statusMessage.contains("Keeping your active Slack status"))
        #expect(SlackProtocol.state.withLock { $0.requests.count } == 1)
    }

    @Test func retriesAPIFailuresAndRecognizesAnAlreadyAppliedStatusAfterResponseLoss() async throws {
        let name = "slack-test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let session = session()
        defer { session.invalidateAndCancel() }
        let current = fixture.reading(20)
        let readings = fixture.baseline() + [current]
        let proposed = SlackProfile(text: "HRV strain: 100/100 (estimate)", emoji: ":red_circle:", expiresAt: Int(current.date.addingTimeInterval(90 * 60).timeIntervalSince1970))
        try SlackProtocol.state.withLock { $0 = .init(replies: [try profile(blank), .init(body: Data("{\"ok\":false,\"error\":\"missing_scope\"}".utf8)),
            try profile(blank), .init(body: Data(), offline: true), try profile(proposed)]) }
        let manager = SlackSyncManager(session: session, defaults: defaults, token: { "synthetic" })
        await #expect(throws: (any Error).self) { try await manager.update(from: readings, now: fixture.now, calendar: fixture.calendar) }
        #expect(manager.statusMessage.contains("missing_scope"))
        await #expect(throws: (any Error).self) { try await manager.update(from: readings, now: fixture.now, calendar: fixture.calendar) }
        try await manager.update(from: readings, now: fixture.now, calendar: fixture.calendar)
        try await manager.update(from: readings, now: fixture.now, calendar: fixture.calendar)
        #expect(SlackProtocol.state.withLock { $0.requests.count } == 5)
    }

    @Test func expiryUsesMeasurementTimeAndDeletionClearsOnlyOwnedStatus() async throws {
        let name = "slack-test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let session = session()
        defer { session.invalidateAndCancel() }
        let current = fixture.reading(45)
        let proposed = SlackProfile(text: "HRV strain: 50/100 (estimate)", emoji: ":large_yellow_circle:", expiresAt: Int(current.date.addingTimeInterval(90 * 60).timeIntervalSince1970))
        let expired = SlackProfile(text: "Old manual status", emoji: ":coffee:", expiresAt: Int(fixture.now.addingTimeInterval(-60).timeIntervalSince1970))
        try SlackProtocol.state.withLock { $0 = .init(replies: [try profile(expired), success, try profile(proposed), success]) }
        let manager = SlackSyncManager(session: session, defaults: defaults, token: { "synthetic" })
        try await manager.update(from: fixture.baseline() + [current], now: fixture.now, calendar: fixture.calendar)
        #expect(manager.estimate?.expiresAt == current.date.addingTimeInterval(90 * 60))
        try await manager.update(from: fixture.baseline(), now: fixture.now, calendar: fixture.calendar)
        #expect(manager.estimate == nil)
        #expect(SlackProtocol.state.withLock { $0.requests.map { $0.url?.lastPathComponent } } == ["users.profile.get", "users.profile.set", "users.profile.get", "users.profile.set"])
    }

    @Test func uncalibratedDataNeverContactsSlackAndProfileCodingMatchesAPI() async throws {
        let name = "slack-test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let session = session()
        defer { session.invalidateAndCancel() }
        SlackProtocol.state.withLock { $0 = .init() }
        let manager = SlackSyncManager(session: session, defaults: defaults, token: { nil })
        try await manager.update(from: [fixture.reading(30)], now: fixture.now, calendar: fixture.calendar)
        #expect(manager.baselineDays == 0)
        #expect(manager.statusMessage.contains("0 of 7"))
        #expect(SlackProtocol.state.withLock { $0.requests.isEmpty })
        let value = SlackProfile(text: "Synthetic", emoji: ":heart:", expiresAt: 123)
        let data = try JSONEncoder().encode(value)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["status_text"] as? String == "Synthetic")
        #expect(object["status_emoji"] as? String == ":heart:")
        #expect(object["status_expiration"] as? Int == 123)
        #expect(try JSONDecoder().decode(SlackProfile.self, from: data) == value)
    }
}
