import AgentAccess
import SSHVault
import SwiftUI

/// Lets AI agents ask for secrets, and shows what they asked for.
struct AgentsPage: View {
    let model: AppModel

    var body: some View {
        let agents = model.agents
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Agents such as Claude Code and Codex can run commands with your secrets without seeing them, and commands on your servers without getting a key. SSH Editor runs each command, and asks you first.").foregroundStyle(.secondary)
                OptionGroup(title: "Access") {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 8) {
                                Text("Let agents ask")
                                Chip { Text("Experimental") }
                            }
                            Text(status.text).font(.caption).foregroundStyle(status.isProblem ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                        }
                        Spacer()
                        Toggle("Let agents ask", isOn: Binding { agents.isOn } set: { agents.isOn = $0 }).toggleStyle(.switch).labelsHidden()
                    }
                    .optionRow(isLast: true)
                }
                if agents.isOn {
                    SetupGroup()
                    SharedFolders(model: model, vault: model.vault)
                    if model.vault.phase == .unlocked {
                        SharedLogins(model: model, vault: model.vault)
                        SharedHosts(model: model, vault: model.vault)
                    }
                }
                AgentLogList(agents: agents)
            }
            .frame(maxWidth: 640)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .task(id: model.refreshCount) { agents.refreshLog() }
    }

    private var status: (text: String, isProblem: Bool) {
        if let problem = model.agents.problem { return (problem, true) }
        return (model.agents.isOn ? "On. SSH Editor stays in the menu bar when you close its window." : "Off. No agent can reach SSH Editor.", false)
    }
}

private struct SetupGroup: View {
    @ViewState private var copied: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            OptionGroup(title: "Set up an agent") {
                row("Claude Code", "claude mcp add --scope user ssh-editor --")
                row("Codex", "codex mcp add ssh-editor --", isLast: true)
            }
            Text("Run the command once in a terminal, then start the agent again. SSH Editor doesn’t change the agent’s settings itself.").font(.caption).foregroundStyle(.secondary)
            if AgentsModel.isInTemporaryPlace { Label("Move SSH Editor to your Applications folder and open it from there first. macOS is running it from a temporary place.", systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange) }
        }
    }

    private func row(_ name: String, _ command: String, isLast: Bool = false) -> some View {
        HStack {
            Text(name)
            Spacer()
            Button(copied == name ? "Copied" : "Copy Setup Command") {
                guard let helper = AgentsModel.helper else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("\(command) '\(helper.replacing("'", with: "'\\''"))'", forType: .string)
                copied = name
            }
            .glassButton()
            .accessibilityLabel("Copy setup command for \(name)")
            .disabled(AgentsModel.helper == nil || AgentsModel.isInTemporaryPlace)
        }
        .optionRow(isLast: isLast)
    }
}

private struct SharedFolders: View {
    let model: AppModel
    let vault: VaultModel

    /// Every folder that has secrets somewhere inside and isn't shared yet.
    private var choices: [String] {
        let all = vault.secrets.flatMap { secret in
            let parts = secret.path.split(separator: "/").dropLast()
            return parts.indices.map { parts[...$0].joined(separator: "/") }
        }
        return Set(all).filter { !AgentService.isShared($0 + "/", vault.sharedFolders) }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            OptionGroup(title: "Shared folders") {
                if vault.phase != .unlocked {
                    HStack {
                        Text(vault.phase == .none ? "You have no vault yet." : "The vault is locked, so agents get nothing.").foregroundStyle(.secondary)
                        Spacer()
                        Button(vault.phase == .none ? "Create One…" : "Unlock…") { model.page = .vault }.glassButton()
                    }
                    .optionRow(isLast: true)
                } else {
                    ForEach(vault.sharedFolders, id: \.self) { folder in
                        let secrets = vault.secrets.filter { AgentService.isShared($0.path, [folder]) }
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(folder)
                                Text(Self.summary(secrets)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Stop Sharing") { Task { await vault.setShared(folder, false) } }.glassButton().accessibilityLabel("Stop sharing \(folder)")
                        }
                        .optionRow(isLast: false)
                    }
                    HStack {
                        Text(vault.sharedFolders.isEmpty ? "Agents see nothing until you share a folder." : "").foregroundStyle(.secondary)
                        Spacer()
                        Menu("Share a Folder") {
                            ForEach(choices, id: \.self) { folder in Button(folder) { vault.prepareForSecrets { Task { await vault.setShared(folder, true) } } } }
                        }
                        .glassMenu()
                        .disabled(choices.isEmpty)
                    }
                    .optionRow(isLast: true)
                }
            }
            Text("Agents see the names of the secrets and fields in these folders, and in the folders inside them. They get a value itself only if you allow that in the secret’s menu, and then you are asked every time.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private static func summary(_ secrets: [Secret]) -> String {
        let readable = secrets.filter(\.isReadableByAgents).count
        return "\(secrets.count) \(secrets.count == 1 ? "secret" : "secrets")" + (readable == 0 ? "" : ", \(readable) of them can be read")
    }
}

private struct SharedHosts: View {
    let model: AppModel
    let vault: VaultModel

    var body: some View {
        let saved = Set((model.inventory?.hosts ?? []).map(\.alias))
        VStack(alignment: .leading, spacing: 8) {
            OptionGroup(title: "Shared servers") {
                ForEach(vault.sharedHosts, id: \.self) { name in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name)
                            if !saved.contains(name) { Text("No host has this name any more.").font(.caption).foregroundStyle(.orange) }
                        }
                        Spacer()
                        Button("Stop Sharing") { model.agents.share(name, false) }.glassButton().accessibilityLabel("Stop sharing \(name)")
                    }
                    .optionRow(isLast: false)
                }
                HStack {
                    Text(vault.sharedHosts.isEmpty ? "Agents can’t use any server until you share one." : "").foregroundStyle(.secondary)
                    Spacer()
                    Menu("Share a Server") {
                        ForEach(model.spaces) { space in
                            let hosts = model.sections(of: space).flatMap(\.rows).map(\.host).filter { !$0.isDisabled && !vault.sharedHosts.contains($0.alias) }
                            if !hosts.isEmpty { Menu(space.name) { ForEach(hosts) { host in Button(host.alias) { model.agents.share(host.alias, true) } } } }
                        }
                    }
                    .glassMenu()
                    .disabled(model.inventory?.hosts.isEmpty != false)
                }
                .optionRow(isLast: true)
            }
            Text("Agents see only the names. They ask for one command at a time, and you see where ssh goes before it runs. To keep a key for such commands only, turn on “Ask before each use” for it on the Vault page.").font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct SharedLogins: View {
    let model: AppModel
    let vault: VaultModel

    var body: some View {
        let shared = vault.logins.filter(\.isShared), others = vault.logins.filter { !$0.isShared }
        OptionGroup(title: "Shared logins") {
            ForEach(shared) { login in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(login.content.title)
                        Text(login.isReadableByAgents ? "\(login.agentName), agents may read its values" : login.agentName).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Stop Sharing") { Task { await vault.setLogin(login, shared: false) } }.glassButton().accessibilityLabel("Stop sharing \(login.content.title)")
                }
                .optionRow(isLast: false)
            }
            HStack {
                Text(shared.isEmpty ? "Agents can’t use any login until you share one." : "").foregroundStyle(.secondary)
                Spacer()
                Menu("Share a Login") {
                    ForEach(others) { login in Button(login.content.username.isEmpty ? login.content.title : "\(login.content.title) (\(login.content.username))") { Task { await vault.setLogin(login, shared: true) } } }
                }
                .glassMenu()
                .disabled(others.isEmpty)
            }
            .optionRow(isLast: true)
        }
    }
}

private struct AgentLogList: View {
    let agents: AgentsModel
    @ViewState private var isClearing = false
    private static let shown = 200

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Log").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                if !agents.entries.isEmpty { Button("Clear…") { isClearing = true }.buttonStyle(.link) }
            }
            Text(agents.entries.isEmpty ? "What agents ask for will be listed here for \(AgentLog.days) days, only on this Mac." : "Kept for \(AgentLog.days) days, only on this Mac. It has no values and nothing that commands printed.").font(.caption).foregroundStyle(.secondary)
            if !agents.entries.isEmpty {
                let entries = Array(agents.entries.prefix(Self.shown))
                GlassGroup {
                    LazyVStack(spacing: 0) {
                        ForEach(entries) { LogRow(entry: $0).optionRow(isLast: $0.id == entries.last?.id) }
                    }
                }
                if agents.entries.count > Self.shown { Text("\(agents.entries.count - Self.shown) older ones aren’t shown.").font(.caption).foregroundStyle(.secondary) }
            }
        }
        .confirmationDialog("Clear the Log?", isPresented: $isClearing) {
            Button("Clear", role: .destructive) { agents.clearLog() }
        } message: { Text("It can’t be brought back.") }
    }
}

private struct LogRow: View {
    let entry: AgentLog.Entry

    private var outcome: (text: String, symbol: String, color: Color) {
        switch entry.outcome {
        case .approved: ("Approved", "checkmark.circle.fill", .green)
        case .remembered: ("Remembered", "checkmark.circle", .green)
        case .denied: ("Denied", "xmark.circle.fill", .red)
        case .unanswered: ("Not answered", "clock", .secondary)
        case .locked: ("Vault was locked", "lock", .secondary)
        case .refused: ("Refused", "exclamationmark.circle", .orange)
        case .answered: ("Names only", "list.bullet", .secondary)
        }
    }

    private var action: String {
        switch entry.tool {
        case "list_secrets": "Listed the shared secrets"
        case "run_command": "Run a command"
        case "read_secret": "Read a value"
        case "add_secret": "Add a secret"
        case "list_hosts": "Listed the shared servers"
        case "run_on_host": "Run a command on a server"
        default: entry.tool
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: outcome.symbol).foregroundStyle(outcome.color).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                if let command = entry.command { Text(command).font(.callout.monospaced()).lineLimit(4) } else { Text(action) }
                if !entry.secrets.isEmpty { Text(entry.secrets.joined(separator: ", ")).font(.caption.monospaced()).foregroundStyle(.secondary) }
                Text([outcome.text, entry.host.map { "On \($0)" }, entry.detail, entry.client, entry.folder.map { ($0 as NSString).abbreviatingWithTildeInPath }].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
            }
            .textSelection(.enabled)
            Spacer(minLength: 8)
            Text(entry.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
        }
    }
}
