import SwiftUI
import UIKit

struct AssistantView: View {
    @State private var address = AppSettings.webhookEndpoint(AppSettings.shared.webhookURL).flatMap {
        AssistantSetup($0.absoluteString)?.resource.absoluteString
    } ?? ""
    @State private var result: String?
    @State private var checking = false
    @State private var selection: AssistantClient?
    @FocusState private var editing: Bool
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.duoLayout) private var duoLayout
    private var columnCount: Int {
        if size.isAccessibilitySize { return 1 }
        if duoLayout.hasActiveDivision { return 2 }
        if duoLayout.isExpandedSurface { return duoLayout.assistantColumnCount }
        return size > .large ? 2 : 3
    }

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
                                let metadata = try await server.check()
                                guard self.server == server else { return }
                                result = metadata.connectionMessage
                            } catch {
                                if self.server == server { result = "Couldn’t verify this server. Check the address and receiver version." }
                            }
                        }
                    } label: {
                        if checking { ProgressView("Checking…") }
                        else { Label("Check server & events", systemImage: "network") }
                    }.disabled(checking)
                    NavigationLink { ReceiverView(setup: server) } label: {
                        Label("Manage Receiver", systemImage: "person.badge.key")
                    }
                }
                if let result { Text(result).font(.subheadline).foregroundStyle(.secondary) }
            } header: { Text("Pulsewire server") } footer: {
                if server == nil {
                    Text("Enter your receiver’s HTTPS origin or /api/mcp URL without credentials or query parameters. To sync this phone, review its /api/health address in Settings → Custom Webhook.")
                } else {
                    Text("Setup uses only the public server address. Checking reads its OAuth metadata. Changing this address leaves your sync destination unchanged.")
                }
            }
            Section {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columnCount), spacing: 22) {
                    ForEach(AssistantClient.allCases) { client in
                        Button {
                            editing = false
                            selection = client
                        } label: {
                            let layout = size.isAccessibilitySize ? AnyLayout(HStackLayout(spacing: 14)) : AnyLayout(VStackLayout(spacing: 8))
                            layout {
                                AssistantIcon(client: client)
                                Text(client.rawValue)
                                    .font(.subheadline.weight(.medium))
                                    .multilineTextAlignment(size.isAccessibilitySize ? .leading : .center)
                                    .minimumScaleFactor(0.85)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: size.isAccessibilitySize ? .leading : .center)
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel(client.rawValue)
                    }
                }
                .padding(.vertical, 12)
                .listRowInsets(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10))
                .disabled(server == nil)
            } header: { Text("Choose an assistant") } footer: {
                Text("Choose the data and duration on your receiver’s approval page. Full access includes all uploads, scores, receiver notes and enabled events. Your iPhone journal stays private.")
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

    private var logo: ImageResource? {
        switch client {
        case .grok: .assistantGrok
        case .chatGPTDot: .assistantChatGPT
        case .claudeDuet: .assistantDuet
        case .muse: .assistantMuse
        case .instinct: .assistantInstinct
        case .openClaw: .assistantOpenClaw
        case .hermes: .assistantHermes
        case .poke: .assistantPoke
        case .other: nil
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        ZStack {
            if let logo {
                Color.white
                Image(logo).resizable().scaledToFit()
                    .padding(client == .openClaw ? 7 : 0)
                    .scaleEffect(client == .grok ? 1.24 : 1)
            } else {
                Color(uiColor: .tertiarySystemFill)
                Image(systemName: "ellipsis").font(.title2.bold()).foregroundStyle(.secondary)
            }
        }
        .frame(width: 54, height: 54)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.12), lineWidth: 0.75))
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
                    Button(client.openLabel, systemImage: "arrow.up.right.square") {
                        if client != .poke { copy(server.resource.absoluteString, label: "Server URL") }
                        openURL(link) { accepted in failed = !accepted }
                    }
                }
                Button(client.copyLabel, systemImage: "doc.on.doc") { copy(client.setupText(server), label: "Setup") }
                if let copied { Label(copied, systemImage: "checkmark.circle").foregroundStyle(.secondary) }
                if failed { Text("Couldn’t open the app. Copy the address and use its web settings.") }
            } footer: {
                Text("Use a sign-in code from Manage Receiver or MCP_APPROVAL_TOKEN only on the approval page at \(server.resource.host() ?? ""). Never paste credentials into chat. The webhook token is for uploads only.")
            }
            Section {
                Text("Ask the assistant to list its tools. If you shared current scores, ask for your latest energy or stress. A one-time approval ends after one successful score request.")
                Button("Copy event request", systemImage: "bell.badge") {
                    copy("Use Pulsewire MCP Events to subscribe to wellness.updated. When a new estimate arrives, use get_current_scores if available and summarize only fresh, approved scores. If events are unavailable, tell me and do not schedule polling.", label: "Event request")
                }
            } header: { Text("After connecting") } footer: {
                Text("Approve score notifications and the callback origin separately on an event-enabled receiver. Copying this request creates no subscription.")
            }
            Section("Assistant without OAuth") {
                Text("In Manage Receiver, create a separate assistant key. Paste it only into the assistant’s secure bearer token field. Never send a key in chat.")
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
