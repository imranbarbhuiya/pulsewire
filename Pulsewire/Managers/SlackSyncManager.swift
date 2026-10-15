import Foundation
import Observation

struct SlackProfile: Codable, Equatable, Sendable {
    let text: String
    let emoji: String
    let expiresAt: Int

    enum CodingKeys: String, CodingKey {
        case text = "status_text"
        case emoji = "status_emoji"
        case expiresAt = "status_expiration"
    }
}

@MainActor
@Observable
final class SlackSyncManager {
    static let shared = SlackSyncManager()
    var statusMessage = "Sync to check your HRV baseline."
    var estimate: HRVStrain.Estimate?
    var baselineDays = 0
    private let session: URLSession
    private let defaults: UserDefaults
    private let token: @MainActor () throws -> String?
    private let publishedKey = "slackPublishedStatus"

    private struct Published: Codable {
        let sampleID: UUID
        let profile: SlackProfile
    }

    private struct Response: Decodable {
        let ok: Bool
        let error: String?
        let profile: SlackProfile?
    }

    init(session: URLSession = .shared, defaults: UserDefaults = .standard,
         token: @escaping @MainActor () throws -> String? = { try AppSettings.shared.slackToken }) {
        self.session = session
        self.defaults = defaults
        self.token = token
    }

    func resetPublishedStatus() {
        defaults.removeObject(forKey: publishedKey)
    }

    func update(from readings: [HRVReading], now: Date = .now, calendar: Calendar = .current) async throws {
        let previous = defaults.data(forKey: publishedKey).flatMap { try? JSONDecoder().decode(Published.self, from: $0) }
        let result = HRVStrain.calculate(readings, now: now, calendar: calendar)
        let next: HRVStrain.Estimate?
        switch result {
        case .noRecentData:
            next = nil
            baselineDays = 0
            statusMessage = "No HRV reading in the last 90 minutes."
        case .calibrating(let days):
            next = nil
            baselineDays = days
            statusMessage = "Building your baseline: \(days) of 7 days."
        case .ready(let value):
            next = value
            baselineDays = value.baselineDays
        }
        estimate = next
        do {
            guard let next else {
                if let previous, previous.profile.expiresAt > Int(now.timeIntervalSince1970),
                   !readings.contains(where: { $0.id == previous.sampleID }) {
                    let current = try await profile()
                    if current == previous.profile { try await setProfile(SlackProfile(text: "", emoji: "", expiresAt: 0)) }
                    resetPublishedStatus()
                }
                return
            }
            let proposed = SlackProfile(text: "HRV strain: \(next.score)/100 (estimate)",
                emoji: next.score >= 70 ? ":red_circle:" : next.score >= 40 ? ":large_yellow_circle:" : ":large_green_circle:",
                expiresAt: Int(next.expiresAt.timeIntervalSince1970))
            if previous?.sampleID == next.sampleID, previous?.profile == proposed {
                statusMessage = "This reading has already been sent to Slack."
                return
            }
            let current = try await profile()
            if current != proposed {
                let active = !current.text.isEmpty && (current.expiresAt == 0 || current.expiresAt > Int(now.timeIntervalSince1970))
                if active && current != previous?.profile {
                    statusMessage = "Keeping your active Slack status. Clear it to start automatic updates."
                    return
                }
                try await setProfile(proposed)
            }
            let published = Published(sampleID: next.sampleID, profile: proposed)
            defaults.set(try JSONEncoder().encode(published), forKey: publishedKey)
            statusMessage = "HRV strain updated on Slack."
        } catch {
            statusMessage = "Slack: \(error.localizedDescription)"
            throw error
        }
    }

    private func profile() async throws -> SlackProfile {
        guard let profile = try await call("users.profile.get").profile else { throw SlackError.invalidResponse }
        return profile
    }

    private func setProfile(_ profile: SlackProfile) async throws {
        struct Body: Encodable { let profile: SlackProfile }
        _ = try await call("users.profile.set", body: JSONEncoder().encode(Body(profile: profile)))
    }

    private func call(_ method: String, body: Data? = nil) async throws -> Response {
        guard let token = try token(), !token.isEmpty else { throw SlackError.notConnected }
        guard let url = URL(string: "https://slack.com/api/\(method)") else { throw SlackError.invalidResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = body ?? Data("{}".utf8)
        let (data, response) = try await session.data(for: request, delegate: NoRedirects())
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { throw SlackError.invalidResponse }
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        guard decoded.ok else { throw SlackError.api(decoded.error ?? "unknown_error") }
        return decoded
    }
}

enum SlackError: LocalizedError {
    case notConnected, invalidResponse
    case api(String)

    var errorDescription: String? {
        switch self {
        case .notConnected: "Save a Slack user token in Settings."
        case .invalidResponse: "Slack could not be reached. Try Sync Now again."
        case .api(let code): "Slack returned \(code). Check your token and its profile read/write permissions."
        }
    }
}
