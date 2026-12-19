import Foundation

/// Derive only the public resource URL. Never forward webhook credentials or arbitrary path components.
struct AssistantSetup: Equatable, Sendable {
    let resource: URL
    let discovery: URL

    init?(_ address: String) {
        guard var parts = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              let host = parts.host, host.contains("."), host.range(of: #"^[A-Za-z0-9.-]+$"#, options: .regularExpression) != nil,
              (1...65535).contains(parts.port ?? 443),
              ["", "/", "/api/health", "/api/health/", "/api/mcp", "/api/mcp/"].contains(parts.percentEncodedPath)
        else { return nil }
        parts.scheme = "https"
        parts.host = host.lowercased()
        parts.path = "/api/mcp"
        guard let resource = parts.url else { return nil }
        parts.path = "/.well-known/oauth-protected-resource/api/mcp"
        guard let discovery = parts.url else { return nil }
        self.resource = resource
        self.discovery = discovery
    }

    struct Metadata: Decodable, Sendable {
        let resource: URL
        let pulsewire_events: [String]?
        let pulsewire_permissions: Int?
        let pulsewire_oauth_ready: Bool?

        var connectionMessage: String {
            guard let version = pulsewire_permissions, version >= 1 else {
                return "Older receiver. Assistants may have full access. Update the receiver before connecting."
            }
            let auth = pulsewire_oauth_ready == true ? "Choose permissions when signing in." :
                "The owner must configure MANAGEMENT_TOKEN or MCP_APPROVAL_TOKEN to enable sign-in."
            let events = pulsewire_events?.isEmpty == false ? "MCP Events available." : "MCP Events off."
            return auth + " " + events
        }
    }

    func check() async throws -> Metadata {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let request = URLRequest(url: discovery, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirects())
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 32_768 else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        let metadata = try JSONDecoder().decode(Metadata.self, from: data)
        guard metadata.resource == resource else { throw URLError(.badServerResponse) }
        return metadata
    }
}

enum AssistantClient: String, CaseIterable, Identifiable {
    case grok = "Grok Bot", chatGPTDot = "ChatGPT Dot", claudeDuet = "Claude Duet"
    case muse = "Muse", instinct = "Instinct", openClaw = "OpenClaw", hermes = "Hermes Agent"
    case poke = "Poke", other = "Something else"
    var id: Self { self }

    func link(_ server: AssistantSetup) -> URL? {
        switch self {
        case .poke:
            var parts = URLComponents(string: "https://poke.com/integrations/new")
            parts?.queryItems = [URLQueryItem(name: "name", value: "Pulsewire"),
                                 URLQueryItem(name: "url", value: server.resource.absoluteString)]
            return parts?.url
        case .claudeDuet: return URL(string: "https://claude.ai/customize/connectors")
        case .chatGPTDot: return URL(string: "https://chatgpt.com/plugins")
        default: return nil
        }
    }

    func setupText(_ server: AssistantSetup) -> String {
        let address = server.resource.absoluteString
        switch self {
        case .openClaw: return "openclaw mcp add pulsewire --url '\(address)' --transport streamable-http --auth oauth && openclaw mcp login pulsewire"
        case .hermes: return "hermes mcp add pulsewire --url '\(address)' --auth oauth"
        case .grok, .muse:
            return "Add Pulsewire as a remote MCP server at \(address) using OAuth. Send me the authorization link. After I approve, list the available tools without reading any health data."
        default: return address
        }
    }

    var instructions: String {
        switch self {
        case .poke: "Review the prefilled Pulsewire name and URL, then connect and approve access."
        case .claudeDuet: "Add a custom connector in Claude. Paste the URL and choose OAuth with automatic registration (DCR). Duet uses the apps connected to the same Claude account."
        case .chatGPTDot: "In ChatGPT on the web, choose Add to create an MCP plugin. Paste the URL, select OAuth and install. Check Plugins in your dot’s profile for access. Your workspace may require admin approval."
        case .grok, .muse: "Send this message in a private chat with \(rawValue), then open the authorization link."
        case .instinct: "In connected apps, add an MCP server, paste the URL and sign in. If that option is missing, ask Instinct to add this URL as a remote MCP server."
        case .openClaw, .hermes: "Run this command on the computer hosting \(rawValue). Complete OAuth in your browser."
        case .other: "Add a remote Streamable HTTP server and choose OAuth with dynamic client registration."
        }
    }

    var openLabel: String {
        switch self {
        case .poke: "Open prefilled setup"
        case .chatGPTDot: "Copy URL & open ChatGPT Plugins"
        case .claudeDuet: "Copy URL & open Claude Connectors"
        default: "Open \(rawValue)"
        }
    }

    var copyLabel: String {
        switch self {
        case .grok, .muse: "Copy setup message"
        case .openClaw, .hermes: "Copy command"
        default: "Copy server URL"
        }
    }
}
