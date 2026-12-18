import SwiftUI
import UIKit

struct AssistantView: View {
    @State private var address = AppSettings.shared.endpoint.flatMap {
        AssistantSetup($0.absoluteString)?.resource.absoluteString
    } ?? ""
    @State private var result: String?
    @State private var checking = false
    @State private var selection: AssistantClient?
    @FocusState private var editing: Bool
    @Environment(\.dynamicTypeSize) private var size
    private var server: AssistantSetup? { AssistantSetup(address) }

    var body: some View {
        List {
            Section {
                TextField("https://your-server.example/api/mcp", text: $address)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($editing)
                    .submitLabel(.done)
                    .onSubmit { editing = false }
                    .accessibilityLabel("MCP server address")
                if let server {
                    Button {
                        editing = false
                        checking = true
                        Task {
                            defer { checking = false }
                            do {
                                let events = try await server.check()
                                guard self.server == server else { return }
                                if let events {
                                    result = events.isEmpty ? "Server found. MCP Events is off." :
                                        "Server found. Available events include " + events.joined(separator: ", ") + "."
                                } else { result = "Server found. This version doesn’t report event support." }
                            } catch {
                                if self.server == server { result = "Couldn’t verify this server. Check the address and receiver version." }
                            }
                        }
                    } label: {
                        if checking { ProgressView("Checking…") }
                        else { Label("Check server & events", systemImage: "network") }
                    }.disabled(checking)
                }
                if let result { Text(result).font(.subheadline).foregroundStyle(.secondary) }
            } header: { Text("Pulsewire server") } footer: {
                if server == nil {
                    Text("Enter your receiver’s HTTPS origin or /api/mcp URL without credentials or query parameters. Save its /api/health webhook in Settings to sync this phone.")
                } else {
                    Text("Setup uses only the public server address. Checking reads its OAuth metadata. Changing this address leaves your sync destination unchanged.")
                }
            }
            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: size.isAccessibilitySize ? 220 : 138), spacing: 12)], spacing: 12) {
                    ForEach(AssistantClient.allCases) { client in
                        Button {
                            editing = false
                            selection = client
                        } label: {
                            HStack(spacing: 10) {
                                AssistantIcon(client: client)
                                Text(client.rawValue).font(.subheadline.weight(.medium))
                                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10).frame(minHeight: 62)
                            .background(.background, in: RoundedRectangle(cornerRadius: 18))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel(client.rawValue)
                    }
                }.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                    .disabled(server == nil).opacity(server == nil ? 0.72 : 1)
            } header: { Text("Choose an assistant") } footer: {
                Text("Once approved, the assistant can read uploaded Health history and scores, read and write server notes, and subscribe to enabled events. Your iPhone journal stays private.")
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Assistants")
        .onChange(of: address) { result = nil }
        .sheet(item: $selection) { client in
            if let server {
                NavigationStack {
                    AssistantConnectView(server: server, client: client)
                        .toolbar { Button("Done") { selection = nil } }
                }
            }
        }
    }
}

private struct AssistantIcon: View {
    let client: AssistantClient

    private var style: (String, Color) {
        switch client {
        case .poke: ("sun.horizon.fill", .blue)
        case .claude: ("sun.max.fill", .orange)
        case .chatGPT: ("bubble.left.and.bubble.right.fill", .teal)
        case .grok: ("circle.lefthalf.filled", .indigo)
        case .muse: ("waveform", .blue)
        case .instinct: ("figure.walk", .purple)
        case .openClaw: ("terminal.fill", .red)
        case .hermes: ("paperplane.fill", .indigo)
        case .other: ("ellipsis", .gray)
        }
    }

    var body: some View {
        Image(systemName: style.0).font(.headline)
            .frame(width: 36, height: 36)
            .foregroundStyle(style.1).background(style.1.opacity(0.14), in: RoundedRectangle(cornerRadius: 11))
            .accessibilityHidden(true)
    }
}

private struct AssistantConnectView: View {
    let server: AssistantSetup
    let client: AssistantClient
    @Environment(\.openURL) private var openURL
    @State private var copied: String?
    @State private var failed = false

    var body: some View {
        List {
            Section {
                HStack {
                    AssistantIcon(client: client)
                    Text(client.rawValue).font(.title2.bold())
                }
                Text(client.instructions)
                Text(client.setupText(server)).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                if let link = client.link(server) {
                    Button(client == .poke ? "Open prefilled setup" : "Copy URL & open \(client.rawValue)", systemImage: "arrow.up.right.square") {
                        if client != .poke { copy(server.resource.absoluteString, label: "Server URL") }
                        openURL(link) { accepted in failed = !accepted }
                    }
                }
                Button(client.copyLabel, systemImage: "doc.on.doc") { copy(client.setupText(server), label: "Setup") }
                if let copied { Label(copied, systemImage: "checkmark.circle").foregroundStyle(.secondary) }
                if failed { Text("Couldn’t open the app. Copy the address and use its web settings.") }
            } footer: {
                Text("Only enter MCP_TOKEN on the authorization page at \(server.resource.host() ?? ""). Never paste credentials into chat. The webhook token is for uploads only.")
            }
            Section {
                Text("Ask the assistant to check get_sync_status. Confirm the last sync time before relying on its answers.")
                Button("Copy event request", systemImage: "bell.badge") {
                    copy("Use Pulsewire MCP Events to subscribe to wellness.updated. When a new estimate arrives, check get_sync_status and summarize only fresh scores. If events are unavailable, tell me and do not schedule polling.", label: "Event request")
                }
            } header: { Text("After connecting") } footer: {
                Text("Send this request to an assistant that supports webhook events. Your server must have MCP Events enabled. Copying the request creates no subscription.")
            }

        }
        .navigationTitle("Connect")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func copy(_ text: String, label: String) {
        UIPasteboard.general.string = text
        copied = "\(label) copied"
        UIAccessibility.post(notification: .announcement, argument: copied)
    }
}
