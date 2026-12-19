import Foundation

struct ReceiverStatus: Decodable, Sendable {
    struct Client: Decodable, Identifiable, Sendable {
        let id: String
        let name: String
        let subscriptions: Int
    }

    let clients: [Client]
    // Older receivers only report OAuth clients. Keep their revoke control available.
    let grants: [AssistantGrant]?
    let eventOrigins: [String]?
    let subscriptions: Int
    let lastEventAt: Double?
    let lastFailureAt: Double?
    let eventsEnabled: Bool
}

struct ReceiverManagement {
    enum Action: Identifiable {
        case revoke(ReceiverStatus.Client), revokeGrant(AssistantGrant), clearSubscriptions, eraseHistory

        var id: String {
            switch self {
            case .revoke(let client): "remove-" + client.id
            case .revokeGrant(let grant): "remove-grant-" + grant.id
            case .clearSubscriptions: "subscriptions"
            case .eraseHistory: "history"
            }
        }

        var payload: [String: String] {
            switch self {
            case .revoke(let client): ["action": "revoke", "clientId": client.id]
            case .revokeGrant(let grant): ["action": "revokeGrant", "id": grant.id]
            case .clearSubscriptions: ["action": "clearSubscriptions"]
            case .eraseHistory: ["action": "eraseHistory", "confirm": "ERASE"]
            }
        }
    }

    struct Approval: Decodable, Sendable {
        let code: String
        let expiresAt: Double
    }

    struct IssuedKey: Decodable, Sendable {
        let id: String
        let key: String
        let expiresAt: Double?
    }

    private struct Success: Decodable { let ok: Bool }

    enum Failure: LocalizedError {
        case unauthorized, unsupported, invalid, offline, changed
        var errorDescription: String? {
            switch self {
            case .unauthorized: "Check the owner’s MANAGEMENT_TOKEN and receiver address. Upload and assistant tokens won’t work."
            case .unsupported: "Update the Pulsewire receiver and configure MANAGEMENT_TOKEN to enable owner controls."
            case .invalid: "Unexpected receiver response. Check the server version and refresh before retrying."
            case .offline: "Couldn’t confirm the result. Refresh connections before trying again."
            case .changed: "Refresh connections. A permission may have changed. Adding access requires a new approval."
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
        if let action { try Self.post(action.payload, to: &request) }
        return request
    }

    private static func post(_ body: some Encodable, to request: inout URLRequest) throws {
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
    }

    func keyRequest(name: String, permissions: AssistantPermissions, duration: AssistantDuration) throws -> URLRequest {
        struct Body: Encodable {
            struct Grant: Encodable {
                let permissions: AssistantPermissions
                let duration: AssistantDuration
            }
            let action = "createKey"
            let name: String
            let request: Grant
        }
        var result = try request(nil)
        try Self.post(Body(name: name, request: .init(permissions: permissions, duration: duration)), to: &result)
        return result
    }

    func approval() async throws -> Approval {
        var request = try request(nil)
        try Self.post(["action": "createApproval"], to: &request)
        let response: Approval = try await send(request)
        guard response.code.range(of: #"^pwa_[a-zA-Z0-9_-]{43}$"#, options: .regularExpression) != nil else {
            throw Failure.invalid
        }
        return response
    }

    func reductionRequest(grant: AssistantGrant, permissions: AssistantPermissions, limitDays: Int?) throws -> URLRequest {
        struct Reduction: Encodable {
            let action = "narrow"
            let id: String
            let version: Int
            let permissions: AssistantPermissions
            let limitDays: Int?
        }
        if let old = grant.permissions.selection, permissions.selection?.isSubset(of: old) != true { throw Failure.changed }
        if let limitDays, !grant.canShorten(to: limitDays) { throw Failure.changed }
        var result = try request(nil)
        try Self.post(Reduction(id: grant.id, version: grant.version, permissions: permissions, limitDays: limitDays), to: &result)
        return result
    }

    func createKey(name: String, permissions: AssistantPermissions, duration: AssistantDuration) async throws -> IssuedKey {
        let result: IssuedKey = try await send(keyRequest(name: name, permissions: permissions, duration: duration))
        guard result.key.range(of: #"^pwk_[a-zA-Z0-9_-]{43}$"#, options: .regularExpression) != nil else {
            throw Failure.invalid
        }
        return result
    }

    func narrow(_ grant: AssistantGrant, to permissions: AssistantPermissions, limitDays: Int?) async throws {
        let result: Success = try await send(reductionRequest(grant: grant, permissions: permissions, limitDays: limitDays))
        guard result.ok else { throw Failure.invalid }
    }

    func load(_ action: Action? = nil) async throws -> ReceiverStatus? {
        if let action {
            let result: Success = try await send(request(action))
            guard result.ok else { throw Failure.invalid }
            return nil
        }
        let status: ReceiverStatus = try await send(request(nil))
        return status
    }

    private func send<T: Decodable & Sendable>(_ request: URLRequest) async throws -> T {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirects())
            switch (response as? HTTPURLResponse)?.statusCode {
            case 200: break
            case 401, 403: throw Failure.unauthorized
            case 409: throw Failure.changed
            case 404, 405, 503: throw Failure.unsupported
            default: throw Failure.invalid
            }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 512_000 else { throw Failure.invalid }
                data.append(byte)
            }
            return try JSONDecoder().decode(T.self, from: data)
        } catch let error as Failure { throw error }
        catch is DecodingError { throw Failure.invalid }
        catch { throw Failure.offline }
    }
}
