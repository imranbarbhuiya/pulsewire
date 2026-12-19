import Foundation
import Testing
@testable import Pulsewire

struct AssistantGrantTests {
    private typealias Selection = AssistantPermissions.Selection

    private func decode(_ permissions: String = #"{"mode":"full"}"#) throws -> AssistantGrant {
        let json = """
        {"id":"11111111-2222-4333-8444-555555555555","version":4,"clientId":"pw_test","name":"Test",
        "kind":"oauth","redirectHost":"assistant.example","permissions":\(permissions),"once":false,
        "createdAt":1799582400000,"expiresAt":null,"lastUsedAt":null,"subscriptions":0}
        """
        return try JSONDecoder().decode(AssistantGrant.self, from: Data(json.utf8))
    }

    private func owner() throws -> ReceiverManagement {
        let setup = try #require(AssistantSetup("https://health.example/api/health"))
        return ReceiverManagement(setup: setup, token: "synthetic-owner-token")
    }

    @Test func emptyDefaultsFailClosedAndOnlyCurrentScoresQualifyForOneRead() {
        var settings = Selection()
        #expect(!settings.isValid(origins: []))
        #expect(!settings.scoresOnly)
        settings.current = [.sleepRegularity]
        #expect(!settings.isValid(origins: []))
        settings.current = [.energy, .stress]
        #expect(settings.isValid(origins: []))
        #expect(settings.scoresOnly)
        settings.noteDays = 7
        #expect(!settings.scoresOnly)
        settings.noteDays = 0
        settings.writeNotes = true
        #expect(!settings.scoresOnly)
        settings.writeNotes = false
        settings.eventMetrics = [.heartRate]
        #expect(!settings.scoresOnly)
        #expect(!settings.isValid(origins: []))
        settings.eventOrigin = "https://callback.example"
        #expect(!settings.isValid(origins: ["https://other.example"]))
        #expect(settings.isValid(origins: ["https://callback.example"]))
        settings.eventMetrics = []
        #expect(!settings.isValid(origins: ["https://callback.example"]))
    }

    @Test func statusParsesCustomPermissionsAndPreservesExactMetricNames() throws {
        let grant = try decode("""
        {"mode":"custom","current":["stress"],"trends":["energy"],"trendDays":30,
        "summaries":["sleep"],"summaryDays":7,"readings":["Heart Rate","HRV (RMSSD)"],"readingDays":7,
        "noteDays":0,"writeNotes":false,"eventMetrics":["Steps"],"wellnessEvents":false,
        "eventOrigin":"https://callback.example"}
        """)
        let selected = try #require(grant.permissions.selection)
        #expect(selected.readings == [.heartRate, .heartRateVariabilityRMSSD])
        #expect(selected.current == [.stress])
        #expect(selected.trendDays == 30)
        #expect(selected.summaryDays == 7)
        #expect(selected.isValid(origins: ["https://callback.example"]))
        #expect(grant.expiry == "Until revoked")
        #expect(grant.canShorten(to: 7))
        #expect(!grant.canShorten(to: 8))
        let encoded = try JSONEncoder().encode(grant.permissions)
        #expect(try JSONDecoder().decode(AssistantPermissions.self, from: encoded) == grant.permissions)
        #expect(throws: DecodingError.self) { try decode(#"{"mode":"unexpected"}"#) }
        #expect(throws: DecodingError.self) { try decode(#"{"mode":"custom","readings":["Steps"]}"#) }
    }

    @Test func grantEditorCannotExpandPermissionsOrReinterpretLatestOnly() {
        var old = Selection()
        old.trends = [.energy, .stress]
        old.readings = [.sleepAnalysis, .bloodOxygen]
        old.readingDays = 30
        old.noteDays = 7
        old.wellnessEvents = true
        old.eventOrigin = "https://callback.example"
        var next = old
        next.trends.remove(.stress)
        next.readings.remove(.sleepAnalysis)
        next.readingDays = 7
        #expect(next.isSubset(of: old))
        next.readingDays = 0
        #expect(!next.isSubset(of: old))
        #expect(!old.isSubset(of: next))
        next.readings = []
        #expect(next.isSubset(of: old))
        next.eventOrigin = "https://other.example"
        #expect(!next.isSubset(of: old))
        next = old
        next.noteDays = 30
        #expect(!next.isSubset(of: old))
        next = old
        next.writeNotes = true
        #expect(!next.isSubset(of: old))
        next = old
        next.trendDays = 30
        #expect(!next.isSubset(of: old))
    }

    @Test func managementEncodesExplicitFullKeyAndFlatCustomSelections() throws {
        let owner = try owner()
        let request = try owner.keyRequest(name: "Synthetic client", permissions: .full, duration: .ongoing)
        #expect(request.url?.absoluteString == "https://health.example/api/manage")
        #expect(request.httpMethod == "POST")
        #expect(!request.httpShouldHandleCookies)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic-owner-token")
        let data = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(body["action"] as? String == "createKey")
        let item = try #require(body["request"] as? [String: Any])
        #expect(item["duration"] as? String == "ongoing")
        #expect(item["permissions"] as? [String: String] == ["mode": "full"])
        var custom = Selection()
        custom.current = [.energy]
        let oneRead = try owner.keyRequest(name: "Test", permissions: .custom(custom), duration: .once)
        let payload = String(decoding: try #require(oneRead.httpBody), as: UTF8.self)
        #expect(payload.contains(#""mode":"custom""#))
        #expect(payload.contains(#""current":["energy"]"#))
        #expect(payload.contains(#""duration":"once""#))
        #expect(!payload.contains("synthetic-owner"))
        #expect(!payload.contains("full"))
    }

    @Test func changesRequireTheGrantVersionAndCannotWidenASelection() throws {
        let owner = try owner()
        let grant = try decode()
        var selection = Selection()
        selection.summaries = [.sleep]
        let request = try owner.reductionRequest(grant: grant, permissions: .custom(selection), limitDays: 7)
        let payload = String(decoding: try #require(request.httpBody), as: UTF8.self)
        #expect(payload.contains(#""version":4"#))
        #expect(payload.contains(#""limitDays":7"#))
        #expect(payload.contains(#""action":"narrow""#))
        let restricted = try decode(String(decoding: try JSONEncoder().encode(AssistantPermissions.custom(selection)), as: UTF8.self))
        #expect(throws: ReceiverManagement.Failure.self) {
            try owner.reductionRequest(grant: restricted, permissions: .full, limitDays: nil)
        }
        let revoke = try owner.request(.revokeGrant(grant))
        let encoded = try #require(revoke.httpBody)
        #expect(try JSONDecoder().decode([String: String].self, from: encoded) == ["action": "revokeGrant", "id": grant.id])
    }

    @Test func olderReceiversNeverImplyScopedAccess() throws {
        let old = #"{"resource":"https://health.example/api/mcp","pulsewire_events":[]}"#
        let new = #"{"resource":"https://health.example/api/mcp","pulsewire_permissions":1,"pulsewire_oauth_ready":true}"#
        let decoder = JSONDecoder()
        #expect(try decoder.decode(AssistantSetup.Metadata.self, from: Data(old.utf8)).connectionMessage.contains("full access"))
        #expect(try decoder.decode(AssistantSetup.Metadata.self, from: Data(new.utf8)).connectionMessage.contains("Choose permissions"))
    }
}
