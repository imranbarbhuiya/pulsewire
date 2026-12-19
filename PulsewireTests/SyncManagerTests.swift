import Testing
import Foundation
import HealthKit
import Synchronization
@testable import Pulsewire

private final class WebhookProtocol: URLProtocol, @unchecked Sendable {
    struct State {
        var requests: [URLRequest] = []
        var statuses: [Int] = []
        var bodies: [Data] = []
    }
    static let state = Mutex(State())
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(contentsOf: buffer.prefix(count))
            }
        }
        let code = Self.state.withLock { state in
            state.requests.append(request)
            state.bodies.append(body)
            return state.statuses.isEmpty ? 204 : state.statuses.removeFirst()
        }
        if code == -1 {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite(.serialized)
@MainActor
struct SyncManagerTests {
    @Test(arguments: [-1, 401, 429, 500, 503, 302])
    func failedUploadPersistsAndNextSyncRetriesSameRequest(status: Int) async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "state.json")
        let store = try SyncStore(file: file)
        let endpoint = try #require(URL(string: "https://example.invalid/health"))
        let fixture = WellnessEstimatesTests()
        let snapshot = fixture.calculate(fixture.history())
        let body = try JSONEncoder().encode(SyncPayload(deviceTimezone: "UTC", syncTimestamp: fixture.now.ISO8601Format(), samples: [], estimates: snapshot))
        let id = UUID()
        let anchor = HKQueryAnchor(fromValue: 7)
        try store.enqueue(.init(id: id, endpoint: endpoint, metrics: ["Steps"], body: body, anchors: ["Steps": SyncStore.archive(anchor)]))
        WebhookProtocol.state.withLock { $0 = .init(statuses: [status, 204]) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WebhookProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let sandbox = SettingsSandbox()
        let manager = try SyncManager(session: session, storeFile: file, settings: sandbox.approved(endpoint, metrics: ["Steps"]))
        await #expect(throws: (any Error).self) { try await manager.deliverPending(store) }
        #expect(store.pending?.id == id)
        #expect(try store.anchor(for: "Steps") == nil)
        let reopened = try SyncStore(file: file)
        try await manager.deliverPending(reopened)
        #expect(reopened.pending == nil)
        #expect(try reopened.anchor(for: "Steps") == anchor)
        let requests = WebhookProtocol.state.withLock { $0.requests }
        #expect(requests.count == 2)
        #expect(WebhookProtocol.state.withLock { $0.bodies } == [body, body])
        #expect(requests.allSatisfy { $0.httpMethod == "POST" && $0.url == endpoint })
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "Idempotency-Key") == id.uuidString })
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "X-Pulsewire-Token") == "synthetic-token" })
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "Content-Type") == "application/json" })
        try await manager.deliverPending(reopened)
        #expect(WebhookProtocol.state.withLock { $0.requests.count } == 2)
    }

    @Test(arguments: [400, 409, 413])
    func permanentPayloadRejectionDiscardsPendingWithoutAdvancingAnchors(status: Int) async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "state.json")
        let store = try SyncStore(file: file)
        let endpoint = try #require(URL(string: "https://example.invalid/health"))
        let anchor = HKQueryAnchor(fromValue: 9)
        try store.enqueue(.init(id: UUID(), endpoint: endpoint, metrics: ["Steps"], body: Data("{}".utf8),
            anchors: ["Steps": SyncStore.archive(anchor)]))
        WebhookProtocol.state.withLock { $0 = .init(statuses: [status]) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WebhookProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let sandbox = SettingsSandbox()
        let manager = try SyncManager(session: session, storeFile: file, settings: sandbox.approved(endpoint, metrics: ["Steps"]))
        await #expect(throws: (any Error).self) { try await manager.deliverPending(store) }
        #expect(store.pending == nil)
        #expect(try store.anchor(for: "Steps") == nil)
        let reopened = try SyncStore(file: file)
        #expect(reopened.pending == nil)
        #expect(try reopened.anchor(for: "Steps") == nil)
    }

    @Test func diagnosticsHistoryPersistsCapsAt25AndClears() {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "state.json")
        let sandbox = SettingsSandbox()
        let manager = SyncManager(storeFile: file, settings: sandbox.settings())
        for i in 1...30 {
            manager.recordLog(trigger: .backgroundRefresh, succeeded: true, changes: i, durationMs: 120, message: "Sync \(i)")
        }
        #expect(manager.syncHistory.count == 25)
        #expect(manager.syncHistory.first?.changes == 30)
        let reopened = SyncManager(storeFile: file, settings: sandbox.settings())
        #expect(reopened.syncHistory.count == 25)
        #expect(reopened.syncHistory.first?.trigger == "BG Refresh")
        reopened.clearDiagnostics()
        #expect(SyncManager(storeFile: file, settings: sandbox.settings()).syncHistory.isEmpty)
    }
}

extension SyncManagerTests {
    @Test func localReportSurvivesRelaunchAndCanBeRemovedWithoutTouchingTheOutbox() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "state.json")
        let report = WellnessReport.example()
        try JSONEncoder().encode(report).write(to: folder.appending(path: "estimates.json"))
        let manager = SyncManager(storeFile: file)
        #expect(manager.report == report)
        manager.clearReport()
        #expect(manager.report == nil)
        #expect(SyncManager(storeFile: file).report == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
}

extension SyncManagerTests {
    private func webhookSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WebhookProtocol.self]
        return URLSession(configuration: configuration)
    }

    private func requestCount() -> Int {
        WebhookProtocol.state.withLock { $0.requests.count }
    }

    @Test func queuedBatchWaitsUnsentWhilePausedAndGoesOutOnceApproved() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "state.json")
        let endpoint = try #require(URL(string: "https://example.invalid/health"))
        let sandbox = SettingsSandbox()
        // An existing install: address, selection and legacy token, but no approval yet.
        sandbox.defaults.set(endpoint.absoluteString, forKey: "webhookURL")
        sandbox.defaults.set(["Steps"], forKey: "enabledMetrics")
        sandbox.secrets["authToken"] = "synthetic-legacy"
        let settings = sandbox.settings()
        let store = try SyncStore(file: file)
        let id = UUID()
        try store.enqueue(.init(id: id, endpoint: endpoint, metrics: ["Steps"], body: Data("{}".utf8), anchors: [:]))
        WebhookProtocol.state.withLock { $0 = .init() }
        let session = webhookSession()
        defer { session.invalidateAndCancel() }
        let manager = SyncManager(session: session, storeFile: file, settings: settings)

        await #expect(throws: SyncError.self) { try await manager.deliverPending(store) }
        await #expect(throws: SyncError.self) { try await manager.sendTestPayload() }
        await #expect(throws: SyncError.self) { try await manager.syncNow(trigger: .manual) }
        await #expect(throws: SyncError.self) { try await manager.syncNow(trigger: .shortcut) }
        #expect(requestCount() == 0)
        #expect(try SyncStore(file: file).pending?.id == id)

        try settings.approveWebhook(url: endpoint, token: "synthetic-reviewed", metrics: ["Steps"])
        try await manager.deliverPending(store)
        let requests = WebhookProtocol.state.withLock { $0.requests }
        #expect(requests.count == 1)
        #expect(requests.first?.value(forHTTPHeaderField: "X-Pulsewire-Token") == "synthetic-reviewed")
        #expect(requests.first?.value(forHTTPHeaderField: "Idempotency-Key") == id.uuidString)
        #expect(try SyncStore(file: file).pending == nil)
    }

    @Test func batchForAnotherAddressNeverReceivesTheToken() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "state.json")
        let old = try #require(URL(string: "https://old.example.invalid/health"))
        let new = try #require(URL(string: "https://new.example.invalid/health"))
        let sandbox = SettingsSandbox()
        let settings = try sandbox.approved(new, metrics: ["Steps"], token: "synthetic-new")
        let store = try SyncStore(file: file)
        try store.enqueue(.init(id: UUID(), endpoint: old, metrics: ["Steps"], body: Data("{}".utf8), anchors: [:]))
        WebhookProtocol.state.withLock { $0 = .init() }
        let session = webhookSession()
        defer { session.invalidateAndCancel() }
        let manager = SyncManager(session: session, storeFile: file, settings: settings)
        await #expect(throws: SyncError.self) { try await manager.deliverPending(store) }
        #expect(requestCount() == 0)
        #expect(store.pending != nil)
    }

    @Test func batchWithMetricsOutsideTheGrantIsNotSent() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "state.json")
        let endpoint = try #require(URL(string: "https://example.invalid/health"))
        let sandbox = SettingsSandbox()
        let settings = try sandbox.approved(endpoint, metrics: ["Steps", "Sleep"])
        settings.enabledMetrics.remove("Sleep")
        let store = try SyncStore(file: file)
        try store.enqueue(.init(id: UUID(), endpoint: endpoint, metrics: ["Steps", "Sleep"], body: Data("{}".utf8), anchors: [:]))
        WebhookProtocol.state.withLock { $0 = .init() }
        let session = webhookSession()
        defer { session.invalidateAndCancel() }
        let manager = SyncManager(session: session, storeFile: file, settings: settings)
        await #expect(throws: SyncError.self) { try await manager.deliverPending(store) }
        #expect(requestCount() == 0)
    }

    @Test func pauseAndDisconnectStopRetriesAndTestPayloads() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "state.json")
        let endpoint = try #require(URL(string: "https://example.invalid/health"))
        let sandbox = SettingsSandbox()
        let settings = try sandbox.approved(endpoint, metrics: ["Steps"])
        let store = try SyncStore(file: file)
        try store.enqueue(.init(id: UUID(), endpoint: endpoint, metrics: ["Steps"], body: Data("{}".utf8), anchors: [:]))
        WebhookProtocol.state.withLock { $0 = .init(statuses: [503, 204]) }
        let session = webhookSession()
        defer { session.invalidateAndCancel() }
        let manager = SyncManager(session: session, storeFile: file, settings: settings)
        await #expect(throws: SyncError.self) { try await manager.deliverPending(store) }
        #expect(requestCount() == 1)

        settings.pauseWebhook()
        await #expect(throws: SyncError.self) { try await manager.deliverPending(store) }
        await #expect(throws: SyncError.self) { try await manager.sendTestPayload() }
        try settings.disconnectWebhook()
        await #expect(throws: SyncError.self) { try await manager.deliverPending(store) }
        await #expect(throws: SyncError.self) { try await manager.sendTestPayload() }
        #expect(requestCount() == 1)
        #expect(store.pending != nil)

        try manager.discardOutbox()
        #expect(try SyncStore(file: file).pending == nil)
        try manager.discardOutbox()
    }

    @Test func testPayloadUsesTheApprovedConnection() async throws {
        let endpoint = try #require(URL(string: "https://example.invalid/health?team=a"))
        let sandbox = SettingsSandbox()
        let settings = try sandbox.approved(endpoint, metrics: ["Steps"], token: "synthetic-test")
        WebhookProtocol.state.withLock { $0 = .init() }
        let session = webhookSession()
        defer { session.invalidateAndCancel() }
        let manager = SyncManager(session: session, storeFile: URL.temporaryDirectory.appending(path: "\(UUID())/state.json"), settings: settings)
        try await manager.sendTestPayload()
        let request = try #require(WebhookProtocol.state.withLock { $0.requests.first })
        #expect(request.url == endpoint)
        #expect(request.value(forHTTPHeaderField: "X-Pulsewire-Token") == "synthetic-test")
    }
}
