import Foundation
import Testing
@testable import Pulsewire

@MainActor
struct PrivacyTests {
    @Test func policyAvailableOffline() throws {
        let policy = try #require(PrivacyPolicyView.policy)
        #expect(policy.contains("Apple Health"))
        #expect(policy.contains("Your choices and deletion"))
    }

    @Test func localRefreshRespectsAgeAndLocalMidnight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Kolkata"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 12)))
        #expect(SyncManager.needsLocalRefresh(asOf: nil, now: now, calendar: calendar))
        #expect(!SyncManager.needsLocalRefresh(asOf: now - 899, now: now, calendar: calendar))
        #expect(SyncManager.needsLocalRefresh(asOf: now - 900, now: now, calendar: calendar))
        #expect(SyncManager.needsLocalRefresh(asOf: now + 1, now: now, calendar: calendar))
        let midnight = calendar.startOfDay(for: now)
        #expect(SyncManager.needsLocalRefresh(asOf: midnight - 1, now: midnight, calendar: calendar))
    }

    @Test func erasingReportIsLocalAndLeavesQueueIntact() throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "state.json")
        let store = try SyncStore(file: file)
        let pendingID = UUID()
        let endpoint = try #require(URL(string: "https://test.example/api/health"))
        try store.enqueue(.init(id: pendingID, endpoint: endpoint, metrics: ["Steps"], body: Data(), anchors: [:]))
        let report = dir.appending(path: "estimates.json")
        try JSONEncoder().encode(DailyHistory.sample()).write(to: report)
        let manager = SyncManager(storeFile: file)
        #expect(manager.report != nil)
        manager.isSyncing = true
        #expect(throws: CancellationError.self) { try manager.eraseCachedReport() }
        #expect(manager.report != nil)
        manager.isSyncing = false
        try manager.eraseCachedReport()
        try manager.eraseCachedReport()
        #expect(manager.report == nil)
        #expect(!FileManager.default.fileExists(atPath: report.path))
        #expect(SyncManager(storeFile: file).report == nil)
        #expect(try SyncStore(file: file).pending?.id == pendingID)
    }

    @Test func ownerRequestsAreExplicitAndSeparateFromUploads() throws {
        let setup = try #require(AssistantSetup("https://receiver.example:8443/api/health"))
        let owner = ReceiverManagement(setup: setup, token: "synthetic-owner-credential")
        let read = try owner.request(nil)
        #expect(read.url?.absoluteString == "https://receiver.example:8443/api/manage")
        #expect(read.httpMethod == "GET")
        #expect(!read.httpShouldHandleCookies)
        #expect(read.httpBody == nil)
        #expect(read.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic-owner-credential")
        #expect(read.value(forHTTPHeaderField: "X-Pulsewire-Token") == nil)
        let json = #"{"clients":[{"id":"pw_one","name":"Test","subscriptions":1}],"subscriptions":2,"lastEventAt":1700000000000,"lastFailureAt":null,"eventsEnabled":true}"#
        let status = try JSONDecoder().decode(ReceiverStatus.self, from: Data(json.utf8))
        let client = try #require(status.clients.first)
        #expect(status.lastFailureAt == nil)
        #expect(status.subscriptions == 2)
        #expect(status.lastEventAt == 1700000000000)
        let actions: [(ReceiverManagement.Action, [String: String])] = [
            (.revoke(client), ["action": "revoke", "clientId": "pw_one"]),
            (.clearSubscriptions, ["action": "clearSubscriptions"]),
            (.eraseHistory, ["action": "eraseHistory", "confirm": "ERASE"])
        ]
        for (action, expected) in actions {
            let write = try owner.request(action)
            #expect(write.url == read.url)
            #expect(write.httpMethod == "POST")
            let data = try #require(write.httpBody)
            #expect(try JSONDecoder().decode([String: String].self, from: data) == expected)
        }
    }
}
