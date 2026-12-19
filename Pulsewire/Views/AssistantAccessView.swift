import SwiftUI
import UIKit

struct AssistantAccessView: View {
    typealias Selection = AssistantPermissions.Selection
    let manager: ReceiverManagement
    let grant: AssistantGrant?
    let origins: [String]
    let onChange: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var name = ""
    @State private var full: Bool
    @State private var selection: Selection
    @State private var duration = AssistantDuration.week
    @State private var limitDays: Int?
    @State private var confirm: Confirmation?
    @State private var issued: ReceiverManagement.IssuedKey?
    @State private var copied = false
    @State private var task: Task<Void, Never>?
    @State private var problem: String?

    private enum Confirmation: String, Identifiable {
        case create = "Create Key", full = "Create Full Access Key", reduce = "Reduce Access", revoke = "Revoke Access"
        var id: Self { self }
    }

    init(manager: ReceiverManagement, grant: AssistantGrant?, origins: [String], onChange: @escaping () -> Void) {
        self.manager = manager
        self.grant = grant
        self.origins = origins
        self.onChange = onChange
        _selection = State(initialValue: grant?.permissions.selection ?? Selection())
        _full = State(initialValue: grant?.permissions == .full)
    }

    private var proposed: AssistantPermissions { full ? .full : .custom(selection) }
    private var old: Selection? { grant?.permissions.selection }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var onceAllowed: Bool { !full && selection.scoresOnly }
    private var valid: Bool {
        guard full || selection.isValid(origins: origins) else { return false }
        if let grant {
            guard proposed != grant.permissions || limitDays != nil else { return false }
            return old.map { !full && selection.isSubset(of: $0) } ?? true
        }
        return !trimmedName.isEmpty && trimmedName.utf16.count <= 80 && (duration != .once || onceAllowed)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let issued {
                    keySection(issued)
                } else {
                    recipient
                    access
                    if !full {
                        AssistantPermissionFields(selection: $selection, limit: old, origins: origins)
                    }
                    submit
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .disabled(task != nil)
            .navigationTitle(issued != nil ? "Assistant Key" : grant == nil ? "New Assistant Key" : "Access Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(issued == nil ? "Close" : "Done") { dismiss() }.disabled(task != nil)
                }
                if task != nil {
                    ToolbarItem(placement: .confirmationAction) { ProgressView() }
                }
            }
        }
        .privacySensitive()
        .interactiveDismissDisabled(task != nil || issued != nil)
        .onChange(of: onceAllowed) { if !onceAllowed && duration == .once { duration = .week } }
        .onChange(of: phase) { if phase == .background { clear(); dismiss() } }
        .onDisappear { clear() }
        .alert(item: $confirm) { action in
            let destructive = action == .revoke || action == .full
            return Alert(title: Text(action.rawValue + "?"), message: Text(details(for: action)),
                         primaryButton: destructive ? .destructive(Text(action.rawValue)) { perform(action) }
                            : .default(Text(action.rawValue)) { perform(action) },
                         secondaryButton: .cancel())
        }
    }

    @ViewBuilder private var recipient: some View {
        Section {
            if let grant {
                Text(grant.name).font(.headline)
                if let host = grant.redirectHost { LabeledContent("Redirect host", value: host) }
                LabeledContent("Connection", value: grant.kind == "key" ? "Assistant key" : "OAuth")
                LabeledContent("Approved", value: AssistantGrant.date(grant.createdAt))
                LabeledContent("Last used", value: grant.lastUsedAt.map(AssistantGrant.date) ?? "No activity")
                LabeledContent("Expires", value: grant.expiry)
                LabeledContent("Subscriptions", value: String(grant.subscriptions))
                DisclosureGroup("Identifiers") {
                    Text("Client").font(.caption).foregroundStyle(.secondary)
                    Text(grant.clientId).font(.caption.monospaced()).textSelection(.enabled)
                    Text("Connection").font(.caption).foregroundStyle(.secondary)
                    Text(grant.id).font(.caption.monospaced()).textSelection(.enabled)
                }
                Button("Revoke Access", role: .destructive) { confirm = .revoke }
            } else {
                TextField("Assistant name", text: $name).autocorrectionDisabled()
                if trimmedName.utf16.count > 80 {
                    Text("Use a shorter name.").foregroundStyle(.orange)
                }
            }
        } header: { Text(manager.setup.resource.host() ?? "Receiver") } footer: {
            if grant != nil {
                Text("Changes can only reduce access. To grant more, approve a new connection. OAuth names are supplied by the assistant.")
            } else {
                Text("Give this key a recognizable name. Anyone with a copy can use the permissions you select.")
            }
        }
    }

    private var access: some View {
        Section {
            if old == nil {
                Picker("Access", selection: $full) {
                    Text("Selected data").tag(false)
                    Text("Full access").tag(true)
                }
                .pickerStyle(.segmented)
            }
            if full {
                Label("All past and future uploads", systemImage: "exclamationmark.shield")
                    .font(.headline).foregroundStyle(.orange)
                Text("Includes readings, sources, scores, sync details, reading and adding receiver notes, and enabled events. This excludes the iPhone journal, owner controls and upload credentials.")
                    .font(.subheadline)
            }
            if let grant {
                if grant.canShorten(to: 7) {
                    Picker("End access", selection: $limitDays) {
                        Text("Keep expiry").tag(Int?.none)
                        Text("In 7 days").tag(Optional(7))
                        if grant.canShorten(to: 30) { Text("In 30 days").tag(Optional(30)) }
                    }
                }
            } else {
                Picker("Expires", selection: $duration) {
                    ForEach(AssistantDuration.allCases.filter { $0 != .once || onceAllowed }, id: \.self) { choice in
                        Text(choice.label).tag(choice)
                    }
                }
            }
        } header: { Text("Permissions") } footer: {
            if grant == nil {
                Text(duration == .once ? "Ends after one successful request or 10 minutes, whichever comes first."
                     : "This controls how long the key works. For a one-time read, select only current scores.")
            }
        }
    }

    private var submit: some View {
        Section {
            if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            if grant == nil {
                Button(full ? "Create Full Access Key" : "Create Key") { confirm = full ? .full : .create }
                    .disabled(!valid)
            } else {
                Button("Reduce Access") { confirm = .reduce }.disabled(!valid)
            }
        } footer: {
            Text(grant == nil ? "Copy the key before leaving the next screen. Never send it in a chat."
                : "Reducing access clears this connection’s subscriptions and queued retries. To stop all access, revoke the connection.")
        }
    }

    private func keySection(_ key: ReceiverManagement.IssuedKey) -> some View {
        Section {
            Label("Key created", systemImage: "checkmark.shield.fill").font(.headline).foregroundStyle(.green)
            LabeledContent("Assistant", value: trimmedName)
            LabeledContent("Access", value: proposed.summary)
            LabeledContent("Expires", value: key.expiresAt.map(AssistantGrant.date) ?? "Until revoked")
            Text("Paste the key into the assistant’s secure bearer token field. Never paste it into a chat.")
            Button(copied ? "Copy Key Again" : "Copy Assistant Key", systemImage: "doc.on.doc") {
                UIPasteboard.general.setItems([["public.utf8-plain-text": key.key]],
                    options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)])
                copied = true
                UIAccessibility.post(notification: .announcement, argument: "Copied for one minute on this iPhone")
            }
            if copied { Text("Copied for one minute on this iPhone.").foregroundStyle(.secondary) }
        } footer: {
            Text("Leaving this screen hides the key permanently. If you lose it, revoke this connection before creating a replacement.")
        }
    }

    private func details(for action: Confirmation) -> String {
        let host = manager.setup.resource.absoluteString
        switch action {
        case .revoke:
            return "Disconnect \(grant?.name ?? "") and remove its event subscriptions. Copies already received cannot be recalled.\n\n\(host)"
        case .reduce:
            let end = limitDays.map { " Ends in \($0) days." } ?? ""
            return "\(grant?.name ?? "") will retain \(proposed.summary).\(end) This stops its event subscriptions and retries.\n\n\(host)"
        case .create, .full:
            return "\(trimmedName)\n\(proposed.summary)\n\(duration.label)\n\n\(host)"
        }
    }

    private func perform(_ action: Confirmation) {
        guard task == nil, action == .revoke || valid else { return }
        problem = nil
        // A lost network response can still mean a change reached the receiver.
        onChange()
        task = Task {
            defer { if !Task.isCancelled { task = nil } }
            do {
                if let grant {
                    if action == .revoke {
                        _ = try await manager.load(.revokeGrant(grant))
                    } else {
                        try await manager.narrow(grant, to: proposed, limitDays: limitDays)
                    }
                    try Task.checkCancellation()
                    dismiss()
                } else {
                    let result = try await manager.createKey(name: trimmedName, permissions: proposed, duration: duration)
                    try Task.checkCancellation()
                    issued = result
                }
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }

    private func clear() {
        task?.cancel()
        task = nil
        issued = nil
        confirm = nil
    }
}
