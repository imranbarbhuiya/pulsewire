import Foundation
import Testing
@testable import Pulsewire

struct AssistantSetupTests {
    @Test func assistantOrderAndAccountSetupLinks() throws {
        #expect(AssistantClient.allCases.map(\.rawValue) == [
            "Grok Bot", "ChatGPT Dot", "Claude Duet", "Muse", "Instinct",
            "OpenClaw", "Hermes Agent", "Poke", "Something else"
        ])
        let server = try #require(AssistantSetup("https://health.example"))
        #expect(AssistantClient.chatGPTDot.link(server)?.absoluteString == "https://chatgpt.com/plugins")
        #expect(AssistantClient.claudeDuet.link(server)?.absoluteString == "https://claude.ai/customize/connectors")
    }

    @Test func publicEndpointIsDerivedFromRecognizedReceiverPaths() throws {
        for suffix in ["", "/", "/api/mcp", "/api/health", "/api/health/"] {
            let server = try #require(AssistantSetup(" https://Receiver.example:8443\(suffix) "))
            #expect(server.resource.absoluteString == "https://receiver.example:8443/api/mcp")
            #expect(server.discovery.path == "/.well-known/oauth-protected-resource/api/mcp")
        }
    }

    @Test func rejectPrivateConfigurationAndUnsafeCommandInput() {
        for address in ["http://a.example", "https://user:token@a.example/api/health",
                        "https://a.example/api/health?key=secret", "https://a.example/#s",
                        "https://a.example/private-token", "https://a.example:80000",
                        "https://a'.example", "https://a%27.example", "https://a.example/$(echo)"] {
            #expect(AssistantSetup(address) == nil)
        }
    }

    @Test func setupUsesOnlyThePublicResource() throws {
        let server = try #require(AssistantSetup("https://health.example/api/health"))
        for client in AssistantClient.allCases {
            #expect(client.setupText(server).contains(server.resource.absoluteString))
            #expect(!client.setupText(server).contains("TOKEN"))
        }
        let link = try #require(AssistantClient.poke.link(server))
        let parts = try #require(URLComponents(url: link, resolvingAgainstBaseURL: false))
        #expect(parts.host == "poke.com")
        #expect(parts.queryItems == [.init(name: "name", value: "Pulsewire"), .init(name: "url", value: server.resource.absoluteString)])
    }
}
