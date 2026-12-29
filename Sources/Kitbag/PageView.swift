import SwiftUI

/// The open page under its breadcrumb.
struct PageView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                if model.page == .hosts, let space = model.currentSpace {
                    HStack(spacing: 8) {
                        ProjectTile(icon: space.icon, size: 24)
                        Text(space.name).font(.title3.weight(.semibold))
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                Label(model.page.title, systemImage: model.page.symbol)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                switch model.page {
                case .hosts:
                    FilterField(text: $model.filter)
                    Button("New Host", systemImage: "plus") { model.sheet = .newHost }
                        .labelStyle(.iconOnly)
                        .glassButton(circle: true)
                        .help("New host (⌘N)")
                    Menu {
                        Button("New Host From Google Cloud…") { model.sheet = .googleCloud }
                        Button("Add Hosts From Tailscale…") { model.sheet = .tailscale }
                        Divider()
                        GroupActions(model: model, group: model.currentSpace?.groupID)
                    } label: { Label("Group", systemImage: "ellipsis").labelStyle(.iconOnly) }
                        .glassMenu(circle: true)
                        .help("Change this group")
                case .knownHosts:
                    FilterField(text: $model.filter)
                    RefreshButton(model: model)
                case .keys: RefreshButton(model: model)
                case .tunnels: TunnelButtons(model: model)
                case .overview: OverviewButtons(model: model)
                case .vault: VaultButtons(model: model)
                case .secrets: SecretButtons(model: model)
                case .logins: LoginButtons(model: model)
                case .snippets: SnippetButtons(model: model)
                case .calculator: CalculatorButtons(model: model)
                case .disk: DiskButtons(disk: model.disk)
                case .agents, .terminal, .files, .connections: EmptyView()
                case .doctor: CheckAgainButton(model: model)
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 20)
            // Clear of the window buttons' line when the sidebar is hidden.
            .frame(height: 48)
            Divider()
            if let error = model.loadError {
                ContentUnavailableView("Can’t Read Your SSH Config", systemImage: "exclamationmark.triangle", description: Text(error))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.inventory == nil {
                Color.clear
            } else {
                switch model.page {
                case .hosts: HostsPage(model: model)
                case .knownHosts: KnownHostsPage(model: model)
                case .keys: KeysPage(model: model)
                case .vault: VaultPage(model: model)
                case .secrets: SecretsPage(model: model)
                case .agents: AgentsPage(model: model)
                case .tunnels: TunnelsPage(model: model, tunnels: model.tunnels)
                case .overview: OverviewPage(model: model, servers: model.servers)
                case .doctor: DoctorPage(model: model)
                case .terminal: TerminalPage(model: model)
                case .logins: LoginsPage(model: model)
                case .files: FilesPage(model: model, files: model.files)
                case .connections: ConnectionsPage(model: model, files: model.files)
                case .snippets: SnippetsPage(model: model, snippets: model.snippets)
                case .calculator: CalculatorPage(model: model, calculator: model.calculator)
                case .disk: DiskPage(model: model, disk: model.disk)
                }
            }
            if model.hasChanges { ChangesBar(model: model) }
        }
    }
}

private struct RefreshButton: View {
    let model: AppModel

    var body: some View {
        Button("Refresh", systemImage: "arrow.clockwise") { model.refresh() }
            .labelStyle(.iconOnly)
            .glassButton(circle: true)
            .help("Look again")
    }
}

/// Shown while there are unsaved edits.
private struct ChangesBar: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                if model.conflicts.isEmpty {
                    Image(systemName: "pencil.circle.fill").foregroundStyle(.tint)
                    Text("Unsaved changes in \((model.draft?.documents.keys.sorted() ?? []).map(model.short).joined(separator: ", "))")
                } else {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("Another program changed \(model.conflicts.map(model.short).joined(separator: ", ")). Your edits can’t be saved over it. Discard them to see the new version.")
                        .lineLimit(2)
                }
                Spacer()
                Button("Discard") { Task { await model.discardChanges() } }.glassButton()
                Button("Review and Save…") { model.review() }
                    .glassButton(prominent: true)
                    .disabled(!model.conflicts.isEmpty)
            }
            .font(.callout)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }
}

/// What can be done with a group; without one, only a new group can be made.
struct GroupActions: View {
    let model: AppModel
    let group: String?

    var body: some View {
        if let group {
            Button("New Group Inside…") { model.promptForGroup(in: group) }
            Button("Rename…") { model.promptToRename(group: group) }
            Button("Delete Group", role: .destructive) { model.removeGroup(group) }
            Divider()
        }
        Button("New Top-Level Group…") { model.promptForGroup(in: nil) }
    }
}

struct FilterField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal.decrease")
                .foregroundStyle(.secondary)
            PlainTextField(placeholder: "Filter", text: $text, onCancel: { text = "" })
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.tertiary)
                    .help("Clear")
            }
        }
        .padding(.horizontal, 10)
        .frame(width: 180, height: 28)
        .liquidGlass(in: Capsule())
    }
}
