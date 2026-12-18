import Foundation

struct ReceiverStatus: Decodable, Sendable {
    struct Client: Decodable, Identifiable, Sendable {
        let id: String
        let name: String
        let subscriptions: Int
    }

    let clients: [Client]
    let subscriptions: Int
    let lastEventAt: Double?
    let lastFailureAt: Double?
    let eventsEnabled: Bool
}

struct ReceiverManagement {
    enum Action: Identifiable {
        case revoke(ReceiverStatus.Client), clearSubscriptions, eraseHistory

        var id: String {
            switch self {
            case .revoke(let client): "remove-" + client.id
            case .clearSubscriptions: "subscriptions"
            case .eraseHistory: "history"
            }
        }

        var payload: [String: String] {
            switch self {
            case .revoke(let client): ["action": "revoke", "clientId": client.id]
            case .clearSubscriptions: ["action": "clearSubscriptions"]
            case .eraseHistory: ["action": "eraseHistory", "confirm": "ERASE"]
            }
        }
    }

    enum Failure: LocalizedError {
        case unauthorized, unsupported, invalid, offline
        var errorDescription: String? {
            switch self {
            case .unauthorized: "Check the owner’s MANAGEMENT_TOKEN and receiver address. Upload and assistant tokens won’t work."
            case .unsupported: "Update the Pulsewire receiver and configure MANAGEMENT_TOKEN to enable owner controls."
            case .invalid: "Unexpected receiver response. Check the server version and refresh before retrying."
            case .offline: "Couldn’t confirm the result. Check your connection and refresh before trying again."
            }
        }
    }

    let setup: AssistantSetup
    let token: String

    func request(_ action: Action?) throws -> URLRequest {
        let endpoint = setup.resource.deletingLastPathComponent().appending(path: "manage")
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpShouldHandleCookies = false
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let action {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(action.payload)
        }
        return request
    }

    func load(_ action: Action? = nil) async throws -> ReceiverStatus? {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(for: request(action), delegate: NoRedirects())
            switch (response as? HTTPURLResponse)?.statusCode {
            case 200: break
            case 401, 403: throw Failure.unauthorized
            case 404, 405, 503: throw Failure.unsupported
            default: throw Failure.invalid
            }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 512_000 else { throw Failure.invalid }
                data.append(byte)
            }
            if action != nil {
                struct Result: Decodable { let ok: Bool }
                guard try JSONDecoder().decode(Result.self, from: data).ok else { throw Failure.invalid }
                return nil
            }
            return try JSONDecoder().decode(ReceiverStatus.self, from: data)
        } catch let error as Failure { throw error }
        catch is DecodingError { throw Failure.invalid }
        catch { throw Failure.offline }
    }
}
