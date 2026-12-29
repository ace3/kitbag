import SSHRuntime
import SwiftUI

/// Port forwards, open ports, and the Cloudflare tunnels of this Mac.
struct TunnelsPage: View {
    let model: AppModel
    @Bindable var tunnels: TunnelsModel

    var body: some View {
        VStack(spacing: 0) {
            GlassTabs(selection: $tunnels.tab, options: [(.forwards, "Port Forwards"), (.ports, "Open Ports"), (.cloudflare, "Cloudflare")])
                .frame(width: 380)
                .padding(.top, 16)
            switch tunnels.tab {
            case .forwards: ForwardList(model: model, tunnels: tunnels)
            case .ports: PortList(model: model, tunnels: tunnels)
            case .cloudflare: CloudflareList(model: model)
            }
        }
        .sheet(item: $tunnels.draft) { TunnelSheet(model: model, draft: $0) }
    }
}

/// The page's own buttons, next to its title.
struct TunnelButtons: View {
    let model: AppModel

    var body: some View {
        let tunnels = model.tunnels
        if tunnels.tab != .forwards {
            Button("Refresh", systemImage: "arrow.clockwise") { if tunnels.tab == .ports { tunnels.showPorts(of: tunnels.portsHost) } else { model.refresh() } }
                .labelStyle(.iconOnly)
                .glassButton(circle: true)
                .help("Look again")
        }
        if tunnels.tab == .forwards {
            Button("New Tunnel", systemImage: "plus") { tunnels.draft = TunnelDraft(alias: model.fileHosts.first ?? "") }
                .labelStyle(.iconOnly)
                .glassButton(circle: true)
                .help("New tunnel")
        }
    }
}

// MARK: Port forwards

private struct ForwardList: View {
    let model: AppModel
    let tunnels: TunnelsModel

    var body: some View {
        let hosts = tunnels.hosts
        if hosts.isEmpty {
            ContentUnavailableView {
                Label("No Tunnels Yet", systemImage: "arrow.left.arrow.right")
            } description: {
                Text("A tunnel opens a port of a server on this Mac, such as a database that only the server itself can reach. Port forwards in your SSH config show up here too.")
            } actions: {
                Button("New Tunnel…") { tunnels.draft = TunnelDraft(alias: model.fileHosts.first ?? "") }.glassButton()
                Button("Look at a Server’s Open Ports") { tunnels.tab = .ports }.glassButton()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    ForEach(hosts, id: \.alias) { HostTunnels(model: model, tunnels: tunnels, alias: $0.alias, forwards: $0.forwards) }
                    Text("Open tunnels keep Kitbag in the menu bar and close when it quits.").font(.caption).foregroundStyle(.secondary)
                }
                .padding(20)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
    }
}

private struct HostTunnels: View {
    let model: AppModel
    let tunnels: TunnelsModel
    let alias: String
    let forwards: [HostForward]

    var body: some View {
        let state = tunnels.states[alias]
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button(alias) { model.host(named: alias).map(model.show) }.buttonStyle(.plain).font(.headline).help("Show this host")
                if state == .connecting { ProgressView().controlSize(.small).accessibilityLabel("Connecting") }
                Spacer()
                if let state { action(state) }
            }
            if let text = text(state) {
                Label(text, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            } else if let trouble = tunnels.troubles[alias] {
                Label(trouble, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            GlassGroup {
                VStack(spacing: 0) { ForEach(forwards) { ForwardLine(model: model, tunnels: tunnels, item: $0).optionRow(isLast: $0 == forwards.last) } }
            }
        }
    }

    private func text(_ state: TunnelsModel.State?) -> String? {
        switch state {
        case nil, .connecting, .open: nil
        case .waiting(let reason): "Connection lost. Kitbag keeps trying. \(reason)"
        case .needsSignIn(let place): "Cloudflare wants you to sign in to \(place.hostname)."
        case .needsApproval(let key): "The key “\(key)” asks before each use."
        case .needsVault: "The key is in the vault. The tunnel opens when you unlock it."
        case .failed(let reason): reason
        }
    }

    @ViewBuilder
    private func action(_ state: TunnelsModel.State) -> some View {
        switch state {
        case .connecting, .open: EmptyView()
        case .waiting: Button("Try Now") { tunnels.open(alias, byUser: true) }.glassButton()
        case .needsSignIn(let place): Button(model.isSigningIn ? "Waiting for the Browser…" : "Sign In…") { model.signIn(to: place, tunnelsOf: alias) }.glassButton().disabled(model.isSigningIn)
        case .needsApproval: Button("Allow…") { tunnels.open(alias, byUser: true) }.glassButton()
        case .needsVault: Button("Unlock the Vault…") { model.page = .vault }.glassButton()
        case .failed: Button("Try Again") { tunnels.open(alias, byUser: true) }.glassButton()
        }
    }
}

private struct ForwardLine: View {
    let model: AppModel
    let tunnels: TunnelsModel
    let item: HostForward

    private var forward: PortForward { item.forward }

    var body: some View {
        let isOpen = tunnels.opened.contains(item), problem = tunnels.problems[item]
        HStack(spacing: 12) {
            Toggle(title, isOn: Binding { tunnels.wanted.contains(item) } set: { tunnels.setOn($0, item) }).toggleStyle(.switch).controlSize(.small).labelsHidden()
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                HStack(spacing: 5) {
                    if isOpen { Circle().fill(.green).frame(width: 7, height: 7).accessibilityHidden(true) }
                    Text(([isOpen ? "Open" : nil, problem?.text, kind, tunnels.isStarting(item) ? "Starts with Kitbag" : nil, tunnels.isConfigured(item) ? "From your SSH config" : nil] as [String?]).compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(problem == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                }
                .font(.caption)
                if forward.isOpenToOthers {
                    Label(forward.kind == .remote ? "Others may reach it on the server, if the server allows that." : "Others on your network can reach this port.", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 0)
            if let port = problem?.otherPort { Button("Use \(String(port)) Instead") { tunnels.use(port: port, for: item) }.glassButton() }
            if isOpen, forward.kind == .local {
                Button("Copy") { copy(forward.entrance) }.glassButton().accessibilityLabel("Copy \(forward.entrance)").help("Copy \(forward.entrance)")
            }
            Menu {
                if forward.kind == .local {
                    Button("Open in Browser") { URL(string: "http://\(forward.entrance)").map { _ = NSWorkspace.shared.open($0) } }.disabled(!isOpen)
                }
                Button("Copy Address") { copy(forward.entrance) }
                Divider()
                Toggle("Start With Kitbag", isOn: Binding { tunnels.isStarting(item) } set: { tunnels.setStarting($0, item) })
                if !tunnels.isConfigured(item) {
                    Button("Add to SSH Config…") { model.addToConfig(item) }.disabled(model.host(named: item.alias).map { !model.canEdit($0) } ?? true)
                    Divider()
                    Button("Delete", role: .destructive) { tunnels.remove(item) }
                }
            } label: { Label("More for \(title)", systemImage: "ellipsis").labelStyle(.iconOnly) }
                .glassMenu(circle: true)
        }
    }

    private var title: String {
        switch forward.kind {
        // “localhost” there is the server itself.
        case .local: "\(forward.entrance) → \(forward.host == "localhost" ? "\(item.alias):\(String(forward.hostPort ?? 0))" : forward.exit ?? "")"
        case .remote: "\(item.alias):\(String(forward.port)) → \(forward.exit ?? "any address, through this Mac")"
        case .dynamic: "\(forward.entrance) → any address, through \(item.alias)"
        }
    }

    private var kind: String {
        switch forward.kind {
        case .local: "To the server"
        case .remote: "From the server to this Mac"
        case .dynamic: "SOCKS proxy"
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

private struct TunnelSheet: View {
    let model: AppModel
    @ViewState var draft: TunnelDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Tunnel").font(.title3.weight(.semibold))
            GlassTabs(selection: $draft.kind, options: [(.local, "To the Server"), (.remote, "From the Server"), (.dynamic, "SOCKS Proxy")])
            Text(help).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Form {
                Picker("Host", selection: $draft.alias) { ForEach(model.fileHosts, id: \.self) { Text($0).tag($0) } }
                if draft.kind == .remote {
                    TextField("Port on the server", text: $draft.port, prompt: Text("9000"))
                    TextField("Leads to", text: $draft.target, prompt: Text("localhost:3000"))
                } else {
                    if draft.kind == .local { TextField("Leads to", text: $draft.target, prompt: Text("localhost:5432")) }
                    TextField("Port on this Mac", text: $draft.port, prompt: Text(draft.kind == .local ? "5432" : "1080"))
                }
                Toggle("Start with Kitbag", isOn: $draft.startsWithApp)
            }
            if draft.forward?.isOpenToOthers == true { Label("Other computers can reach a port with this address.", systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Cancel") { model.tunnels.draft = nil }.keyboardShortcut(.cancelAction)
                Button("Open") {
                    guard let forward = draft.forward else { return }
                    model.tunnels.add(HostForward(alias: draft.alias, forward: forward), startsWithApp: draft.startsWithApp)
                    model.tunnels.draft = nil
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.forward == nil || draft.alias.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private var help: String {
        switch draft.kind {
        case .local: "Opens a port on this Mac that leads to an address the server can reach. “localhost” is the server itself."
        case .remote: "Opens a port on the server that leads to an address this Mac can reach. “localhost” is this Mac."
        case .dynamic: "Opens a proxy on this Mac. Programs that use it reach everything the server can."
        }
    }
}

// MARK: Open ports

private struct PortList: View {
    let model: AppModel
    let tunnels: TunnelsModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("Ports of", selection: Binding { tunnels.portsHost ?? "" } set: { model.showPorts(of: $0.isEmpty ? nil : $0) }) {
                    Text("This Mac").tag("")
                    Divider()
                    ForEach(model.fileHosts, id: \.self) { Text($0).tag($0) }
                }
                .fixedSize()
                if tunnels.isLookingAtPorts { ProgressView().controlSize(.small).accessibilityLabel("Looking") }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .frame(maxWidth: 760)
            if let problem = tunnels.portsProblem {
                ContentUnavailableView("Can’t List the Ports", systemImage: "exclamationmark.triangle", description: Text(problem)).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let ports = tunnels.ports, ports.isEmpty {
                ContentUnavailableView("No Open Ports", systemImage: "circle.dashed", description: Text("No program waits for connections there.")).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if let ports = tunnels.ports {
                            GlassGroup { LazyVStack(spacing: 0) { ForEach(ports) { row($0).optionRow(isLast: $0 == ports.last) } } }
                            Text(tunnels.portsHost == nil ? "Programs on this Mac that wait for TCP connections. Kitbag only shows them." : "Programs on the server that wait for TCP connections. The server names only programs of the user you sign in as.")
                                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4)
                        }
                    }
                    .padding(20)
                    .frame(maxWidth: 760, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .onAppear { if tunnels.ports == nil, !tunnels.isLookingAtPorts, tunnels.portsProblem == nil { tunnels.showPorts(of: tunnels.portsHost) } }
    }

    private func row(_ port: ListeningPort) -> some View {
        HStack(spacing: 12) {
            Text(String(port.port)).font(.callout.monospacedDigit().weight(.semibold)).frame(width: 52, alignment: .trailing).textSelection(.enabled)
            VStack(alignment: .leading, spacing: 2) {
                Text(port.program ?? "Another user’s program").foregroundStyle(port.program == nil ? .secondary : .primary).lineLimit(1).truncationMode(.middle)
                Text([port.usualUse.map { "Usually \($0)" }, port.isPrivate ? "Only from the machine itself" : port.addresses.contains("*") ? "Open to its network" : "Open on \(port.addresses.joined(separator: ", "))", port.processID.map { "Process \($0)" }].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let alias = tunnels.portsHost {
                if let item = tunnels.forward(to: port, of: alias), tunnels.wanted.contains(item) {
                    Button(tunnels.opened.contains(item) ? "On \(item.forward.entrance)" : "Opening…") { tunnels.tab = .forwards }.glassButton().help("Show the tunnel")
                } else {
                    Button("Open on This Mac") { tunnels.bring(port, of: alias) }.glassButton().accessibilityLabel("Open port \(String(port.port)) on this Mac")
                }
            }
        }
    }
}

// MARK: Cloudflare

/// The Cloudflare tunnels that run on this Mac. Read-only.
private struct CloudflareList: View {
    let model: AppModel
    @ViewState private var tunnels: [Tunnel]?

    var body: some View {
        Group {
            if let tunnels, tunnels.isEmpty {
                ContentUnavailableView("No Tunnels on This Mac", systemImage: "cloud", description: Text("A cloudflared tunnel shows up here while it runs, or when a launch service starts it."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(tunnels ?? []) { TunnelCard(model: model, tunnel: $0) }
                        if tunnels != nil {
                            Text("Kitbag only shows these. Start, stop or change them with cloudflared or in Cloudflare’s dashboard.").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4)
                        }
                    }
                    .frame(maxWidth: 760)
                    .padding(20)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .task(id: model.refreshCount) {
            let home = model.home
            tunnels = await Task.detached { await TunnelList.find(home: home) }.value
        }
    }
}

private struct TunnelCard: View {
    let model: AppModel
    let tunnel: Tunnel

    /// Running without a connection to Cloudflare is as good as down.
    private var state: (symbol: String, color: Color, text: String) {
        switch (tunnel.processID, tunnel.connections) {
        case (nil, _): ("stop.circle", .secondary, "Not running")
        case (_, 0): ("exclamationmark.triangle.fill", .orange, "Running, but not connected to Cloudflare")
        case (_, let count?): ("checkmark.circle.fill", .green, count == 1 ? "1 connection to Cloudflare" : "\(count) connections to Cloudflare")
        case (_, nil): ("questionmark.circle", .secondary, "Running. It doesn’t say whether it is connected.")
        }
    }

    var body: some View {
        GlassGroup {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: state.symbol).font(.system(size: 16)).foregroundStyle(state.color).frame(width: 20).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(tunnel.name).font(.headline)
                    Text(state.text)
                    if tunnel.usesToken {
                        Text("It runs with a token, so its hostnames are in Cloudflare’s dashboard.").foregroundStyle(.secondary)
                    }
                    if tunnel.processID != nil, !tunnel.usesToken, tunnel.configPath == nil {
                        Text("None of your config files describes it. Another app may have started it.").foregroundStyle(.secondary)
                    }
                    ForEach(tunnel.routes, id: \.self) { Text("\($0.hostname) → \($0.service)") }
                    Text([tunnel.processID.map { "Process \($0)" }, tunnel.service.map { "Started by \($0)" } ?? (tunnel.processID == nil ? nil : "Not started by a launch service"), tunnel.configPath.map(model.short), tunnel.program.map(model.short)]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
        }
        .accessibilityElement(children: .combine)
    }
}
