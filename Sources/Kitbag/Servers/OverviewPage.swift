import SSHRuntime
import SwiftUI

/// How the user's servers are doing, and one command on several of them.
struct OverviewPage: View {
    let model: AppModel
    @Bindable var servers: ServersModel

    var body: some View {
        VStack(spacing: 0) {
            if servers.selected == nil || servers.tab == .run {
                GlassTabs(selection: $servers.tab, options: [(.servers, "Servers"), (.run, "Run a Command")])
                    .frame(width: 280)
                    .padding(.top, 16)
            }
            switch servers.tab {
            case .servers:
                if let alias = servers.selected { ServerDetail(model: model, servers: servers, alias: alias) } else { ServerCards(model: model, servers: servers) }
            case .run: RunPage(model: model, runs: model.runs)
            }
        }
        .onAppear { servers.appeared() }
        .onDisappear { servers.disappeared() }
        .sheet(isPresented: $servers.isChoosing) { WatchSheet(model: model, servers: servers) }
        .alert(item: $servers.question) { question in
            Alert(title: Text("\(question.change.title) “\(question.container.name)” on “\(question.alias)”?"), message: Text(question.change == .start ? "The container starts with the settings it was made with." : "Whatever uses this container has to do without it \(question.change == .stop ? "until you start it again" : "for a moment")."),
                  primaryButton: .default(Text(question.change.title)) { servers.perform(question) }, secondaryButton: .cancel())
        }
    }
}

/// The page's own buttons, next to its title.
struct OverviewButtons: View {
    let model: AppModel

    var body: some View {
        if model.servers.tab == .servers {
            Button("Refresh", systemImage: "arrow.clockwise") { model.servers.refresh() }.labelStyle(.iconOnly).glassButton(circle: true).help("Look again")
            Button("Choose Servers", systemImage: "plus") { model.servers.isChoosing = true }.labelStyle(.iconOnly).glassButton(circle: true).help("Choose the servers to show")
        }
    }
}

private struct WatchSheet: View {
    let model: AppModel
    let servers: ServersModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Servers in the Overview").font(.title3.weight(.semibold))
            Text("Kitbag signs in to these while the page is open, and only reads.").font(.callout).foregroundStyle(.secondary)
            HostChooser(model: model, isOn: servers.isWatched) { servers.watch($0, $1) }.frame(height: 340)
            HStack {
                Spacer()
                Button("Done") { servers.isChoosing = false }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}

/// Every host that is turned on, by group, each with a checkbox.
struct HostChooser: View {
    let model: AppModel
    let isOn: (String) -> Bool
    let set: (String, Bool) -> Void
    @ViewState private var filter = ""

    var body: some View {
        let sections = model.hostSections(matching: filter)
        VStack(alignment: .leading, spacing: 8) {
            FilterField(text: $filter)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(sections, id: \.id) { section in
                        let isAll = section.hosts.allSatisfy(isOn)
                        HStack {
                            Text(section.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                            Spacer()
                            Button(isAll ? "None" : "All") { section.hosts.forEach { set($0, !isAll) } }.buttonStyle(.link).font(.caption).accessibilityLabel("\(isAll ? "None" : "All") of \(section.title)")
                        }
                        .padding(.top, 6)
                        ForEach(section.hosts, id: \.self) { alias in
                            Toggle(alias, isOn: Binding { isOn(alias) } set: { set(alias, $0) }).toggleStyle(.checkbox).lineLimit(1)
                        }
                    }
                }
                .padding(.trailing, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

// MARK: All servers

private struct ServerCards: View {
    let model: AppModel
    let servers: ServersModel

    var body: some View {
        if servers.watched.isEmpty {
            ContentUnavailableView {
                Label("No Servers Yet", systemImage: SidebarPage.overview.symbol)
            } description: {
                Text("See at a glance how busy your servers are, how full their disks are, and which services failed. Nothing has to be installed on them.")
            } actions: {
                Button("Choose Servers…") { servers.isChoosing = true }.glassButton()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 270, maximum: 420), spacing: 14, alignment: .top)], spacing: 14) {
                        ForEach(servers.watched, id: \.self) { ServerCard(model: model, servers: servers, alias: $0) }
                    }
                    Text("Kitbag only looks, and only while this page is open.").font(.caption).foregroundStyle(.secondary)
                }
                .padding(20)
            }
        }
    }
}

private struct ServerCard: View {
    let model: AppModel
    let servers: ServersModel
    let alias: String

    var body: some View {
        let state = servers.states[alias], link = servers.links[alias], problem = link?.text(afterUnlock: "Unlock it to look at this server.")
        VStack(alignment: .leading, spacing: 10) {
            Button { servers.selected = alias } label: {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        LinkDot(link: link, hasConcerns: state?.concerns.isEmpty == false)
                        Text(alias).font(.headline).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        if let uptime = state?.uptime { Text("Up \(Self.time(uptime))").font(.caption).foregroundStyle(.secondary).fixedSize() }
                    }
                    if let state {
                        VStack(spacing: 7) {
                            if let busy = state.busy { Meter(title: "Processor", share: busy, isBad: state.isOverloaded) }
                            if let memory = state.memory { Meter(title: "Memory", share: memory.share, isBad: state.isMemoryNearlyFull) }
                            if let disk = state.fullestDisk { Meter(title: state.disks.count > 1 ? "Disk \(disk.path)" : "Disk", share: disk.share, isBad: disk.isNearlyFull) }
                        }
                        // Old numbers while there is no connection.
                        .opacity(problem == nil ? 1 : 0.45)
                    } else if problem == nil { ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 60).accessibilityLabel("Connecting") }
                    if problem == nil, let state {
                        Text(state.concerns.isEmpty ? "All fine" : state.concerns.joined(separator: " · ")).font(.caption).foregroundStyle(state.concerns.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange)).lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Self.spoken(alias, state, problem))
            if let problem, let link {
                Text(problem).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                ServerLinkButton(model: model, state: link) { servers.open(alias, byUser: true) }.controlSize(.small)
            }
        }
        .padding(14)
        .liquidGlass(in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contextMenu { ServerActions(model: model, servers: servers, alias: alias) }
    }

    /// Such as “12 days” or “3 hours”.
    static func time(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.units(allowed: [.days, .hours, .minutes], width: .wide, maximumUnitCount: 1).locale(Locale(identifier: "en_US")))
    }

    private static func spoken(_ alias: String, _ state: ServerState?, _ problem: String?) -> String {
        guard problem == nil, let state else { return "\(alias), \(problem ?? "connecting")" }
        return ([alias] + [state.busy.map { "processor \(percent($0))" }, state.memory.map { "memory \(percent($0.share))" }, state.fullestDisk.map { "disk \(percent($0.share))" }].compactMap(\.self) + state.concerns).joined(separator: ", ")
    }
}

private func percent(_ share: Double) -> String { "\(Int((share * 100).rounded()))%" }
private func size(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .memory).locale(Locale(identifier: "en_US"))) }

private struct LinkDot: View {
    let link: ServerLink?
    let hasConcerns: Bool

    var body: some View {
        Circle().fill(link == .open ? hasConcerns ? Color.orange : .green : .secondary).frame(width: 8, height: 8).accessibilityHidden(true)
    }
}

/// How much of something is used, with the number next to it.
private struct Meter: View {
    let title: String
    let share: Double
    var isBad = false
    var detail: String?

    var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 6) {
                Text(title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 6)
                if let detail { Text(detail).foregroundStyle(.secondary) }
                // Not by color alone.
                if isBad { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel("Needs a look") }
                Text(percent(share)).monospacedDigit().frame(minWidth: 34, alignment: .trailing)
            }
            .font(.caption)
            GeometryReader { area in
                Capsule().fill(.quaternary).overlay(alignment: .leading) { Capsule().fill(isBad ? AnyShapeStyle(.orange) : AnyShapeStyle(.tint)).frame(width: max(share > 0 ? 4 : 0, area.size.width * share)) }
            }
            .frame(height: 5)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// What can be done with a server, in its card's context menu and on its own page.
private struct ServerActions: View {
    let model: AppModel
    let servers: ServersModel
    let alias: String

    var body: some View {
        Button("Open a Terminal") { model.openTerminal(alias) }
        Button("Browse Files") { model.browseFiles(alias) }
        Button("Show Open Ports") { model.showPorts(of: alias) }
        Button("Show Settings") { model.host(named: alias).map(model.show) }
        Divider()
        Button("Remove From Overview") { servers.watch(alias, false) }
    }
}

// MARK: One server

private struct ServerDetail: View {
    let model: AppModel
    @Bindable var servers: ServersModel
    let alias: String

    var body: some View {
        let link = servers.links[alias], state = servers.states[alias]
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button("All Servers", systemImage: "chevron.left") { servers.selected = nil }.glassButton().keyboardShortcut("[", modifiers: .command).help("All servers (⌘[)")
                LinkDot(link: link, hasConcerns: state?.concerns.isEmpty == false)
                Text(alias).font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                if link == .connecting { ProgressView().controlSize(.small).accessibilityLabel("Connecting") }
                Spacer()
                GlassTabs(selection: $servers.part, options: [(.state, "State"), (.containers, "Containers")]).frame(width: 210)
                Menu { ServerActions(model: model, servers: servers, alias: alias) } label: { Label("More for \(alias)", systemImage: "ellipsis").labelStyle(.iconOnly) }.glassMenu(circle: true)
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .frame(maxWidth: 820)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let link, let text = link.text(afterUnlock: "Unlock it to look at this server.") {
                        HStack {
                            Label(text, systemImage: "exclamationmark.triangle").textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            ServerLinkButton(model: model, state: link) { servers.open(alias, byUser: true) }
                        }
                        .font(.callout)
                    }
                    switch servers.part {
                    case .state: if let state { StateView(model: model, alias: alias, state: state) }
                    case .containers: ContainersView(model: model, servers: servers, alias: alias)
                    }
                }
                .padding(20)
                .frame(maxWidth: 820, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
    }
}

private struct StateView: View {
    let model: AppModel
    let alias: String
    let state: ServerState

    var body: some View {
        if !state.concerns.isEmpty {
            VStack(alignment: .leading, spacing: 4) { ForEach(state.concerns, id: \.self) { Label($0, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) } }.font(.callout)
        }
        OptionGroup(title: "Now") {
            if let busy = state.busy { Meter(title: "Processor", share: busy, isBad: state.isOverloaded, detail: state.processors.map { $0 == 1 ? "1 processor" : "\($0) processors" }).optionRow(isLast: false) }
            if let memory = state.memory { Meter(title: "Memory", share: memory.share, isBad: state.isMemoryNearlyFull, detail: "\(size(memory.used)) of \(size(memory.total))").optionRow(isLast: false) }
            if let swap = state.swap { Meter(title: "Swap", share: swap.share, detail: "\(size(swap.used)) of \(size(swap.total))").optionRow(isLast: false) }
            if state.load.count == 3 { line("Load over 1, 5 and 15 minutes", state.load.map { $0.formatted(.number.precision(.fractionLength(2)).locale(Locale(identifier: "en_US"))) }.joined(separator: "   ")) }
            if let uptime = state.uptime { line("Running for", ServerCard.time(uptime)) }
            line("System", state.system ?? "Unknown", isLast: true)
        }
        if !state.disks.isEmpty {
            OptionGroup(title: "Disks") { ForEach(state.disks) { disk in Meter(title: disk.path, share: disk.share, isBad: disk.isNearlyFull, detail: "\(size(disk.free)) free").optionRow(isLast: disk == state.disks.last) } }
        }
        if let failed = state.failed {
            OptionGroup(title: "Failed Services") {
                if failed.isEmpty { Text("None").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).optionRow(isLast: true) }
                ForEach(failed) { service in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(service.name).textSelection(.enabled)
                            if !service.description.isEmpty { Text(service.description).font(.caption).foregroundStyle(.secondary) }
                        }
                        .lineLimit(1)
                        Spacer()
                        if let command = ServerState.logCommand(of: service.name) { Button("Show Log") { model.openTerminal(alias, task: .init(title: "Log of \(service.name)", command: command)) }.glassButton().accessibilityLabel("Show the log of \(service.name)") }
                    }
                    .optionRow(isLast: service == failed.last)
                }
            }
        }
        if !state.programs.isEmpty {
            OptionGroup(title: "Busiest Programs") {
                ForEach(state.programs) { program in
                    HStack(spacing: 12) {
                        Text(program.name).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Text(String(program.id)).font(.caption).foregroundStyle(.tertiary).help("Process number")
                        Spacer(minLength: 0)
                        Text(size(program.memory)).foregroundStyle(.secondary)
                        Text(percent(program.busy)).frame(width: 44, alignment: .trailing)
                    }
                    .monospacedDigit()
                    .accessibilityElement(children: .combine)
                    .optionRow(isLast: program == state.programs.last)
                }
            }
        }
    }

    private func line(_ title: String, _ value: String, isLast: Bool = false) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).monospacedDigit().foregroundStyle(.secondary).textSelection(.enabled)
        }
        .optionRow(isLast: isLast)
    }
}

// MARK: Containers

private struct ContainersView: View {
    let model: AppModel
    let servers: ServersModel
    let alias: String

    var body: some View {
        switch servers.containers[alias] {
        case nil: if servers.links[alias]?.needsUser != true { ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 120).accessibilityLabel("Looking for containers") }
        case ServersModel.Containers.none?: ContentUnavailableView("No Docker Here", systemImage: "shippingbox", description: Text("This server has neither Docker nor Podman, or your user there can’t find them."))
        case .problem(let text)?:
            ContentUnavailableView {
                Label("Can’t List the Containers", systemImage: "exclamationmark.triangle")
            } description: { Text(text).textSelection(.enabled) } actions: {
                if text.contains("may not use docker") { Link("What Docker Says About Access", destination: URL(string: "https://docs.docker.com/engine/install/linux-postinstall/")!) }
            }
        case .list(let list)?:
            if list.containers.isEmpty { ContentUnavailableView("No Containers", systemImage: "shippingbox", description: Text("\(list.tool.rawValue.capitalized) has none, not even stopped ones.")) } else {
                ForEach(groups(list), id: \.title) { group in
                    OptionGroup(title: group.title) { ForEach(group.containers) { ContainerRow(model: model, servers: servers, alias: alias, list: list, container: $0).optionRow(isLast: $0 == group.containers.last) } }
                }
                if list.tool == .podman { Text("Podman only shows the containers of the user you sign in as.").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    /// By Compose project, those without one last.
    private func groups(_ list: ContainerList) -> [(title: String, containers: [Container])] {
        let all = Dictionary(grouping: list.containers) { $0.project ?? "" }
        return all.keys.sorted { ($0.isEmpty ? 1 : 0, $0) < ($1.isEmpty ? 1 : 0, $1) }.map { ($0.isEmpty ? all.count > 1 ? "Others" : "Containers" : $0, all[$0]!) }
    }
}

private struct ContainerRow: View {
    let model: AppModel
    let servers: ServersModel
    let alias: String
    let list: ContainerList
    let container: Container

    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(container.isUnhealthy ? Color.orange : container.isUp ? .green : .secondary).frame(width: 8, height: 8).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(container.name).textSelection(.enabled)
                Text([container.status, container.image, container.ports].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).help(container.ports)
            }
            .lineLimit(1)
            .truncationMode(.middle)
            Spacer(minLength: 0)
            if servers.changing.contains(container.id) { ProgressView().controlSize(.small).accessibilityLabel("Working") } else {
                if let command = list.logCommand(of: container) { Button("Logs") { model.openTerminal(alias, task: .init(title: "Logs of \(container.name)", command: command)) }.glassButton().accessibilityLabel("Logs of \(container.name)") }
                Menu {
                    if let command = list.shellCommand(in: container) { Button("Open a Shell") { model.openTerminal(alias, task: .init(title: "Shell in \(container.name)", command: command)) }.disabled(container.phase != .running) }
                    Divider()
                    if container.isUp {
                        Button("Restart…") { servers.question = .init(alias: alias, container: container, change: .restart) }
                        Button("Stop…") { servers.question = .init(alias: alias, container: container, change: .stop) }
                    } else { Button("Start…") { servers.question = .init(alias: alias, container: container, change: .start) } }
                } label: { Label("More for \(container.name)", systemImage: "ellipsis").labelStyle(.iconOnly) }.glassMenu(circle: true)
            }
        }
    }
}
