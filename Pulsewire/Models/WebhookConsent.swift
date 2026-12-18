import Foundation

/// Secret storage seam so settings can be tested without touching the real Keychain.
protocol SecretStore: Sendable {
    func store(key: String, value: String) throws
    func retrieve(key: String) throws -> String?
    func delete(key: String) throws
}

extension KeychainHelper: SecretStore {}

/// The reviewed address and its credential, committed together as one Keychain item.
/// A single item write is atomic, so a token can never be paired with an address it was not saved for.
struct WebhookConnection: Codable, Equatable, Sendable {
    let address: String
    let token: String?
}

/// The explicit approval to send the listed metrics to `address`. Kept in UserDefaults so pausing,
/// and shrinking the grant when a metric is turned off, cannot fail.
struct WebhookApproval: Codable, Equatable, Sendable {
    let address: String
    let metrics: Set<String>
}

enum WebhookConsentError: LocalizedError, Equatable {
    case invalidAddress, invalidToken, noMetrics, selectionChanged

    var errorDescription: String? {
        switch self {
        case .invalidAddress: "Enter a valid HTTPS URL with a hostname and no username, password or fragment."
        case .invalidToken: "The auth token can't contain line breaks or control characters."
        case .noMetrics: "Select at least one metric to share."
        case .selectionChanged: "Your metric selection changed. Review the metrics again before connecting."
        }
    }
}
