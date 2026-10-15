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
    var statusMessage = "Sync to estimate stress and energy."
    private let session: URLSession
    private let defaults: UserDefaults
    private let token: @MainActor () throws -> String?
    private let publishedKey = "slackPublishedStatus"

    private struct Published: Codable {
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

    func update(_ snapshot: WellnessEstimates, now: Date = .now) async throws {
        let previous = defaults.data(forKey: publishedKey).flatMap { try? JSONDecoder().decode(Published.self, from: $0) }
        let fresh = [snapshot.stress, snapshot.energy].compactMap { $0 }.allSatisfy { $0.isFresh(at: now) }
        let hasScore = snapshot.stress != nil || snapshot.energy != nil
        do {
            guard fresh, hasScore, let expiry = snapshot.expiresAt else {
                statusMessage = snapshot.state == "calibrating" ? "Building your baseline: \(snapshot.baselineDays) of 7 days." : "No fresh estimates. Check Health access and recent readings."
                if let previous {
                    let current = try await profile()
                    if current == previous.profile { try await setProfile(SlackProfile(text: "", emoji: "", expiresAt: 0)) }
                    resetPublishedStatus()
                }
                return
            }
            let severity = max(snapshot.stress?.value ?? 0, snapshot.energy.map { 100 - $0.value } ?? 0)
            let proposed = SlackProfile(text: snapshot.slackText,
                emoji: severity >= 70 ? ":red_circle:" : severity >= 40 ? ":large_yellow_circle:" : ":large_green_circle:",
                expiresAt: Int(expiry.timeIntervalSince1970))
            if previous?.profile == proposed {
                statusMessage = "These estimates have already been sent to Slack."
                return
            }
            let current = try await profile()
            if current != proposed {
                let active = (!current.text.isEmpty || !current.emoji.isEmpty) && (current.expiresAt == 0 || current.expiresAt > Int(now.timeIntervalSince1970))
                if active && current != previous?.profile {
                    statusMessage = "Keeping your active Slack status. Clear it to start automatic updates."
                    return
                }
                try await setProfile(proposed)
            }
            defaults.set(try JSONEncoder().encode(Published(profile: proposed)), forKey: publishedKey)
            statusMessage = "Stress and energy updated on Slack."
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
