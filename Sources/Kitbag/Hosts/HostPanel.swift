import SSHConfigKit
import SSHRuntime
import SwiftUI

/// One host: its settings and where each comes from, its text in the file, and everything ssh would use.
struct HostPanel: View {
    @Bindable var model: AppModel
    let host: HostEntry
    @ViewState private var isUnlocking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(host.alias)
                            .font(.title3.weight(.semibold))
                            .textSelection(.enabled)
                        if host.isDisabled {
                            Text("Turned off").font(.caption).foregroundStyle(.secondary)
                        } else if !host.otherNames.isEmpty {
                            Text("Also \(host.otherNames.joined(separator: ", "))").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("Close", systemImage: "xmark") { model.select(nil) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Close the panel")
                }
                HStack(spacing: 8) {
                    if host.isDisabled {
                        Button { model.setDisabled(false, host) } label: { Label("Turn On", systemImage: "power") }
                            .glassButton(prominent: true)
                            .disabled(model.isManaged(host))
                    } else {
                        Button { model.connect(host) } label: { Label("Connect", systemImage: "terminal") }
                            .glassButton(prominent: true)
                            .help("Runs ssh \(host.alias) in \(model.terminalApp.title)")
                        Button { model.copyCommand(host) } label: { Label("Copy Command", systemImage: "doc.on.doc") }
                            .glassButton()
                    }
                    Menu { HostActions(model: model, host: host) } label: { Label("More", systemImage: "ellipsis").labelStyle(.iconOnly) }
                        .glassMenu(circle: true)
                        .help("More actions")
                }
                if !host.isDisabled {
                    GlassTabs(selection: $model.panelTab, options: [(.settings, "Settings"), (.test, "Test"), (.file, "File"), (.history, "History"), (.all, "All")])
                }
            }
            .padding(16)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if model.isManaged(host) {
                        HStack(alignment: .firstTextBaseline) {
                            Label("A script writes this file, so its hosts are locked.", systemImage: "lock")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Unlock…") { isUnlocking = true }.buttonStyle(.link)
                        }
                        .font(.callout)
                    } else if model.isWrittenByScript(host) {
                        Label("Unlocked. The script that writes this file can replace your edits.", systemImage: "lock.open").font(.callout).foregroundStyle(.secondary)
                    }
                    if !host.isDisabled, let key = model.guardedKey(of: host) {
                        Label("Its key “\(key.name)” asks before each use, so Connect opens in Kitbag.", systemImage: "hand.raised").font(.callout)
                    } else if !host.isDisabled, model.needsVault(host) {
                        HStack(alignment: .firstTextBaseline) {
                            Label("Its key is in the vault, which isn’t unlocked.", systemImage: "key.slash")
                            Spacer()
                            Button("Open Vault") { model.page = .vault }.buttonStyle(.link)
                        }
                        .font(.callout)
                    }
                    if host.isDisabled {
                        Text("Its lines are kept in the file as comments, so ssh doesn’t know this host.").font(.callout).foregroundStyle(.secondary)
                        HostFile(model: model, host: host)
                    } else {
                        switch model.panelTab {
                        case .settings: HostSettings(model: model, host: host)
                        case .test: HostTest(model: model, host: host)
                        case .file: HostFile(model: model, host: host)
                        case .history: HostHistory(model: model, host: host)
                        case .all: AllOptions(model: model, host: host)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .alert("Unlock Files Written by a Script?", isPresented: $isUnlocking) {
            Button("Unlock") { model.unlock(host) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The script can replace your edits the next time it runs, and may stop working if a line it looks for is gone. The files lock again when you quit.")
        }
    }
}

/// What can be done with a host besides connecting; in the panel's menu and the row's context menu.
struct HostActions: View {
    let model: AppModel
    let host: HostEntry

    var body: some View {
        let isLocked = model.isManaged(host)
        if model.terminalApp != .builtIn { Button("Open in Kitbag") { model.openTerminal(host.alias) }.keyboardShortcut("o", modifiers: [.command, .shift]).disabled(host.isDisabled) }
        Button("Browse Files") { model.browseFiles(host.alias) }.keyboardShortcut("b", modifiers: [.command, .shift]).disabled(host.isDisabled)
        Button("Show Overview") { model.showOverview(of: host.alias) }.disabled(host.isDisabled)
        Button("Show Open Ports") { model.showPorts(of: host.alias) }.disabled(host.isDisabled)
        Button("Duplicate") { model.duplicate(host) }.keyboardShortcut("d", modifiers: .command).disabled(isLocked || host.isDisabled)
        Menu("Move to Group") {
            GroupChoices(model: model, current: host.groupID) { model.move(host, toGroup: $0) }
        }
        .disabled(isLocked || host.isDisabled)
        Button(host.isDisabled ? "Turn On" : "Turn Off") { model.setDisabled(!host.isDisabled, host) }.disabled(isLocked)
        if model.agents.isOn, model.vault.phase == .unlocked {
            let isShared = model.vault.sharedHosts.contains(host.alias)
            Button(isShared ? "Stop Sharing With Agents" : "Share With Agents") { model.agents.share(host.alias, !isShared) }.disabled(host.isDisabled && !isShared)
        }
        Divider()
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: host.file)]) }
        Divider()
        Button("Delete", role: .destructive) { model.remove(host) }.disabled(isLocked)
    }
}

/// Every group by its path, and none.
struct GroupChoices: View {
    let model: AppModel
    let current: String?
    let choose: (String?) -> Void

    var body: some View {
        ForEach(model.groupChoices, id: \.id) { choice in
            Toggle(choice.title, isOn: Binding { current == choice.id } set: { _ in choose(choice.id) })
        }
        Divider()
        Toggle("Ungrouped", isOn: Binding { current == nil } set: { _ in choose(nil) })
    }
}

// MARK: Settings

/// Whether tmux or screen keeps the session. An app setting, not part of the SSH config.
private struct KeeperChoice: View {
    let model: AppModel
    let alias: String

    var body: some View {
        let keeper = model.keeper(of: alias)
        VStack(alignment: .leading, spacing: 6) {
            OptionGroup(title: "Terminal in Kitbag") {
                HStack {
                    Text("Keep the session in")
                    Spacer()
                    Menu(keeper?.program.rawValue ?? "Nothing") {
                        Toggle("Nothing", isOn: Binding { keeper == nil } set: { _ in model.setKeeper(nil, of: alias) })
                        ForEach(SessionKeeper.Program.allCases) { program in
                            Toggle(program.rawValue, isOn: Binding { keeper?.program == program } set: { _ in model.setKeeper(SessionKeeper(program, name: keeper?.name ?? "main"), of: alias) })
                        }
                    }
                    .menuStyle(.button)
                    .buttonStyle(.borderless)
                    .fixedSize()
                }
                .optionRow(isLast: keeper == nil)
                if let keeper {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("Session name").fixedSize()
                        EditField(value: keeper.name, placeholder: "main", label: "Session name") { name in
                            guard let new = SessionKeeper(keeper.program, name: name) else { return false }
                            model.setKeeper(new, of: alias)
                            return true
                        }
                    }
                    .optionRow(isLast: true)
                }
            }
            if let keeper { Text("Connecting joins this \(keeper.program.rawValue) session on the server, or starts it. Programs in it go on when the connection drops.").font(.caption).foregroundStyle(.secondary) }
        }
    }
}

private struct HostSettings: View {
    let model: AppModel
    let host: HostEntry
    /// Lines being added, shown as an empty field until they have a value.
    @ViewState private var adding: String?
    @ViewState private var isChoosingOption = false
    @ViewState private var addingForward: ForwardKind?

    /// Shown by the groups above the other options.
    private static let shown: Set<String> = ["hostname", "user", "port", "proxyjump", "proxycommand", "identityfile", "localforward", "remoteforward", "dynamicforward"]

    var body: some View {
        let config = model.inventory!.config, resolution = config.resolve(host.alias)
        let own = model.draft?.ownOptions(of: host) ?? []
        let isLocked = !model.canEdit(host)
        VStack(alignment: .leading, spacing: 18) {
            OptionGroup(title: "Address") {
                field("Name", value: ([host.alias] + host.otherNames).joined(separator: " "), isLocked: isLocked) { model.setNames($0, of: host) }
                single("HostName", "Address", fallback: host.alias, own, resolution, isLocked)
                single("User", "User", fallback: NSUserName(), own, resolution, isLocked)
                single("Port", "Port", fallback: "22", own, resolution, isLocked)
                HStack {
                    Text("Group")
                    Spacer()
                    Menu(model.groupTitle(host.groupID)) {
                        GroupChoices(model: model, current: host.groupID) {
                            model.move(host, toGroup: $0)
                            // Follow it, so the panel stays open.
                            model.inventory?.host(id: host.id).map(model.show)
                        }
                    }
                        .menuStyle(.button)
                        .buttonStyle(.borderless)
                        .fixedSize()
                        .disabled(isLocked)
                }
                .optionRow(isLast: true)
            }
            OptionGroup(title: "Route") { route(own, resolution, isLocked) }
            OptionGroup(title: "Keys") { keys(own, resolution, isLocked) }
            forwards(own, resolution, isLocked)
            KeeperChoice(model: model, alias: host.alias)
            others(own, resolution, isLocked)
        }
    }

    // MARK: Rows

    private func field(_ title: String, value: String, placeholder: String = "", note: String? = nil, isLocked: Bool, isLast: Bool = false, commit: @escaping (String) -> Bool) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(title).fixedSize()
                if isLocked {
                    Spacer(minLength: 0)
                    Text(value.isEmpty ? placeholder : value).foregroundStyle(value.isEmpty ? .secondary : .primary).textSelection(.enabled).multilineTextAlignment(.trailing)
                } else {
                    EditField(value: value, placeholder: placeholder, label: title, onCommit: commit)
                }
            }
            if let note { Text(note).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing) }
        }
        .optionRow(isLast: isLast)
    }

    /// An option with one value. An empty field shows the value ssh uses without it.
    private func single(_ keyword: String, _ title: String, fallback: String, _ own: [ConfigDraft.OwnOption], _ resolution: ConfigResolution, _ isLocked: Bool) -> some View {
        let key = keyword.lowercased(), mine = own.first { $0.key == key }, winner = resolution[key]
        return field(title, value: mine?.text ?? "", placeholder: winner?.value ?? fallback, note: note(winner, isOwn: mine != nil), isLocked: isLocked) {
            model.setOption(mine?.keyword ?? keyword, to: $0, of: host)
        }
    }

    /// Where a value comes from when it isn't this host's own line.
    private func note(_ winner: ResolvedValue?, isOwn: Bool) -> String? {
        guard let winner else { return nil }
        guard let source = source(winner) else { return nil }
        return isOwn ? "Not used: “\(winner.value)” is set earlier, \(source.prefix(1).lowercased() + source.dropFirst())" : source
    }

    private func document(_ value: ResolvedValue) -> ConfigDocument { model.inventory!.config.document(at: value.file)! }

    /// `nil` for a value set in this host's own section.
    private func source(_ value: ResolvedValue) -> String? {
        if value.file == host.file, value.headerLine == host.headerLine { return nil }
        let header = value.headerLine.map { document(value).lines[$0].text.trimmingCharacters(in: .whitespaces) } ?? "the top of the file"
        return "From \(header) (\(model.short(value.file)):\(value.line + 1))"
    }

    // MARK: Route

    @ViewBuilder
    private func route(_ own: [ConfigDraft.OwnOption], _ resolution: ConfigResolution, _ isLocked: Bool) -> some View {
        let auto = model.draft?.autoRoute(of: host)
        // The Auto route has a row of its own.
        let undecided = resolution.undecided.filter { $0.file != host.file || $0.line != auto?.line }
        let showsAuto = auto != nil || !isLocked && host.route != .direct, isEnd = undecided.isEmpty && !showsAuto
        let mine = own.first { ["proxyjump", "proxycommand"].contains($0.key) && $0.text.lowercased() != "none" }
        let winner = [resolution["proxyjump"], resolution["proxycommand"]].compactMap { $0 }.min { $0.order < $1.order }
        HStack {
            Text("Connects")
            Spacer()
            Menu(host.route.title) {
                Button("Direct") { choose(.direct) }
                Button("Cloudflare") { choose(.cloudflare(program: AppModel.cloudflaredPath)) }
                Menu("Through a Host") {
                    ForEach(model.inventory!.hosts.filter { $0.id != host.id && !$0.isDisabled }) { other in
                        Button(other.alias) { choose(.jump(other.alias)) }
                    }
                }
                Button("With Another Command…") { model.finishEditing(); adding = "ProxyCommand" }
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .fixedSize()
            .disabled(isLocked)
        }
        .optionRow(isLast: mine == nil && adding != "ProxyCommand" && winner == nil && isEnd)
        if adding == "ProxyCommand" {
            newField("ProxyCommand", example: "nc -X 5 -x proxy:1080 %h %p") { model.edit("Change Route", host) { [text = $0] in try $0.setRoute(.command(text), of: $1) } }
        } else if let mine {
            field(mine.key == "proxyjump" ? "Through" : "Command", value: mine.text, note: note(winner, isOwn: true), isLocked: isLocked, isLast: isEnd) {
                model.setOption(mine.keyword, index: mine.index, to: $0, of: host)
            }
        } else if let winner, let source = source(winner) {
            OptionRow(title: "Set by", value: winner.value, source: source, isLast: isEnd)
        }
        if case .jump(let hops) = host.route {
            let targets = hops.compactMap(model.host(named:))
            if !targets.isEmpty {
                HStack(spacing: 12) {
                    ForEach(targets) { target in Button("Show \(target.alias)") { model.show(target) }.buttonStyle(.link) }
                }
                .optionRow(isLast: isEnd)
            }
        }
        if showsAuto {
            field("Auto route", value: auto?.address ?? "", placeholder: "Address on your own network", note: "Goes straight there while it answers. ssh checks for up to a second each time you connect.",
                  isLocked: isLocked, isLast: undecided.isEmpty) { address in
                model.edit(address.isEmpty ? "Remove Auto Route" : "Set Auto Route", host) { try $0.setAutoRoute(address, of: $1) }
            }
        }
        ForEach(Array(undecided.enumerated()), id: \.offset) { index, place in
            VStack(alignment: .leading, spacing: 3) {
                Text("Can change when you connect").font(.callout.weight(.medium))
                Text(model.inventory!.config.document(at: place.file)!.lines[place.line].text.trimmingCharacters(in: .whitespaces))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Text("\(model.short(place.file)):\(place.line + 1)").font(.caption).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .optionRow(isLast: index == undecided.count - 1)
        }
    }

    private func choose(_ route: RouteChoice) {
        model.finishEditing()
        adding = nil
        model.edit("Change Route", host) { try $0.setRoute(route, of: $1) }
    }

    // MARK: Keys

    @ViewBuilder
    private func keys(_ own: [ConfigDraft.OwnOption], _ resolution: ConfigResolution, _ isLocked: Bool) -> some View {
        let mine = own.filter { $0.key == "identityfile" }
        let inherited = (resolution.values["identityfile"] ?? []).filter { source($0) != nil }
        ForEach(mine) { key in
            HStack(spacing: 8) {
                if isLocked {
                    Text(key.text).textSelection(.enabled)
                    Spacer(minLength: 0)
                } else {
                    EditField(value: key.text, label: "Key file", alignment: .left) { model.setOption(key.keyword, index: key.index, to: $0, of: host) }
                    Button("Choose", systemImage: "folder") { chooseKey { _ = model.setOption(key.keyword, index: key.index, to: $0, of: host) } }
                        .help("Choose a key file")
                    Button("Remove", systemImage: "minus.circle") { remove(key) }
                        .help("Remove this key from the host. The file stays.")
                }
            }
            .rowButtons()
            .optionRow(isLast: isLocked && inherited.isEmpty && key == mine.last)
        }
        ForEach(Array(inherited.enumerated()), id: \.offset) { index, value in
            OptionRow(title: "", value: value.value, source: source(value), isLast: isLocked && index == inherited.count - 1)
        }
        if isLocked {
            if mine.isEmpty, inherited.isEmpty { Text("ssh’s usual keys").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).optionRow(isLast: true) }
        } else {
            HStack {
                Text(mine.isEmpty && inherited.isEmpty ? "ssh’s usual keys" : "").foregroundStyle(.secondary)
                Spacer()
                let names = model.vault.publicNames
                if names.isEmpty {
                    Button("Add Key…") { chooseKey { _ = model.setOption("IdentityFile", index: mine.count, to: $0, of: host) } }.buttonStyle(.link)
                } else {
                    Menu("Add Key") {
                        Section("From the vault") {
                            ForEach(names, id: \.self) { name in
                                Button(name) { model.finishEditing(); _ = model.setOption("IdentityFile", index: mine.count, to: VaultModel.path(ofPublicKey: name), of: host) }
                            }
                        }
                        Button("Choose a File…") { chooseKey { _ = model.setOption("IdentityFile", index: mine.count, to: $0, of: host) } }
                    }
                    .menuStyle(.button).buttonStyle(.borderless).fixedSize()
                }
            }
            .optionRow(isLast: true)
        }
    }

    private func remove(_ option: ConfigDraft.OwnOption) {
        model.finishEditing()
        _ = model.setOption(option.keyword, index: option.index, to: "", of: host)
    }

    private func chooseKey(_ use: @escaping (String) -> Void) {
        model.finishEditing()
        let panel = NSOpenPanel()
        panel.message = "Choose a private key"
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: "\(model.home)/.ssh")
        if panel.runModal() == .OK, let path = panel.url?.path { use(model.short(path)) }
    }

    // MARK: Port forwarding

    @ViewBuilder
    private func forwards(_ own: [ConfigDraft.OwnOption], _ resolution: ConfigResolution, _ isLocked: Bool) -> some View {
        let mine = own.filter { ForwardKind.of($0.key) != nil }
        let inherited = ForwardKind.allCases.flatMap { resolution.values[$0.key] ?? [] }.filter { source($0) != nil }
        if !isLocked || !mine.isEmpty || !inherited.isEmpty {
            OptionGroup(title: "Port forwarding") {
                ForEach(mine) { option in
                    ForwardRow(kind: ForwardKind.of(option.key)!, text: option.text, isLocked: isLocked) { model.setOption(option.keyword, index: option.index, to: $0, of: host) } remove: { remove(option) }
                }
                ForEach(Array(inherited.enumerated()), id: \.offset) { _, value in
                    OptionRow(title: document(value).lines[value.line].directive.flatMap { ForwardKind.of($0.keyword.lowercased())?.title } ?? "", value: value.value, source: source(value))
                }
                if let kind = addingForward {
                    ForwardRow(kind: kind, isLocked: false) { add(kind.rawValue, $0) } remove: { addingForward = nil }
                }
                if !isLocked {
                    HStack {
                        Text(mine.isEmpty && inherited.isEmpty && addingForward == nil ? "None" : "").foregroundStyle(.secondary)
                        Spacer()
                        Menu("Add Forward") {
                            ForEach(ForwardKind.allCases) { kind in Button(kind.title) { model.finishEditing(); addingForward = kind } }
                        }
                        .menuStyle(.button).buttonStyle(.borderless).fixedSize()
                    }
                    .optionRow(isLast: true)
                }
            }
        }
    }

    // MARK: Other options

    @ViewBuilder
    private func others(_ own: [ConfigDraft.OwnOption], _ resolution: ConfigResolution, _ isLocked: Bool) -> some View {
        let mine = own.filter { !Self.shown.contains($0.key) }
        let inherited = resolution.values.filter { !Self.shown.contains($0.key) }.values.flatMap { $0 }.filter { source($0) != nil }.sorted { $0.order < $1.order }
        if !mine.isEmpty || !inherited.isEmpty || !isLocked {
            OptionGroup(title: "Other options") {
                ForEach(mine) { option in
                    let winner = resolution.values[option.key]?.first
                    VStack(alignment: .trailing, spacing: 2) {
                        HStack(spacing: 8) {
                            Text(option.keyword).fixedSize().help(OptionInfo.named(option.key)?.help ?? "")
                            if isLocked {
                                Spacer(minLength: 0)
                                Text(option.text).textSelection(.enabled).multilineTextAlignment(.trailing)
                            } else {
                                OptionValue(option: option) { model.setOption(option.keyword, index: option.index, to: $0, of: host) }
                                Button("Remove", systemImage: "minus.circle") { remove(option) }.help("Remove this option")
                            }
                        }
                        // Lists such as forwards add up, so nothing overrides them.
                        if let note = note(winner, isOwn: true), !["sendenv", "setenv", "certificatefile"].contains(option.key) {
                            Text(note).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                        }
                    }
                    .rowButtons()
                    .optionRow(isLast: isLocked && inherited.isEmpty && option == mine.last)
                }
                if let adding, adding != "ProxyCommand" {
                    if let choices = OptionInfo.named(adding)?.choices, !choices.isEmpty {
                        HStack {
                            Text(adding)
                            Spacer()
                            Menu("Choose") {
                                ForEach(choices, id: \.self) { choice in Button(choice) { add(adding, choice) } }
                            }
                            .menuStyle(.button).buttonStyle(.borderless).fixedSize()
                            Button("Cancel", systemImage: "xmark.circle") { self.adding = nil }
                        }
                        .rowButtons()
                        .optionRow(isLast: false)
                    } else {
                        newField(adding, example: OptionInfo.named(adding)?.example ?? "") { add(adding, $0) }
                    }
                }
                ForEach(Array(inherited.enumerated()), id: \.offset) { index, value in
                    OptionRow(title: document(value).lines[value.line].directive?.keyword ?? "", value: value.value.isEmpty ? "(empty)" : value.value, source: source(value),
                              isLast: isLocked && index == inherited.count - 1)
                }
                if !isLocked {
                    HStack {
                        Spacer()
                        Button("Add Option…") { model.finishEditing(); isChoosingOption = true }
                            .buttonStyle(.link)
                            .popover(isPresented: $isChoosingOption, arrowEdge: .leading) {
                                OptionPicker { keyword in
                                    isChoosingOption = false
                                    adding = keyword
                                }
                            }
                    }
                    .optionRow(isLast: true)
                }
            }
        }
    }

    @discardableResult
    private func add(_ keyword: String, _ value: String) -> Bool {
        adding = nil
        addingForward = nil
        let count = model.draft?.ownOptions(of: host).count { $0.key == keyword.lowercased() } ?? 0
        return model.setOption(keyword, index: count, to: value, of: host)
    }

    /// The row for a line that isn't in the file yet. Leaving it empty adds nothing.
    private func newField(_ keyword: String, example: String, commit: @escaping (String) -> Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(keyword).fixedSize()
                EditField(value: "", placeholder: example, label: keyword, focusesOnAppear: true, onCommit: commit) { adding = nil }
            }
            if let help = OptionInfo.named(keyword)?.help { Text(help).font(.caption).foregroundStyle(.secondary) }
        }
        .optionRow(isLast: false)
    }
}

/// A choice for options with fixed values, otherwise a field.
private struct OptionValue: View {
    let option: ConfigDraft.OwnOption
    let commit: (String) -> Bool

    var body: some View {
        let choices = OptionInfo.named(option.key)?.choices ?? []
        if choices.contains(option.text.lowercased()) || choices.contains(option.text) {
            Spacer(minLength: 0)
            Menu(option.text) {
                ForEach(choices, id: \.self) { choice in Button(choice) { _ = commit(choice) } }
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .fixedSize()
        } else {
            EditField(value: option.text, label: option.keyword, onCommit: commit)
        }
    }
}

/// Finds an option by name or by what it does.
private struct OptionPicker: View {
    let choose: (String) -> Void
    @ViewState private var query = ""

    var body: some View {
        let text = query.trimmingCharacters(in: .whitespaces)
        let named = OptionInfo.all.filter { $0.keyword.localizedCaseInsensitiveContains(text) }
        let found = text.isEmpty ? OptionInfo.all : named + OptionInfo.all.filter { !$0.keyword.localizedCaseInsensitiveContains(text) && $0.help.localizedCaseInsensitiveContains(text) }
        VStack(spacing: 0) {
            PlainTextField(placeholder: "Search options", text: $query, focusesOnAppear: true, onSubmit: { if let first = found.first { choose(first.keyword) } })
                .padding(12)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(found) { option in
                        Button { choose(option.keyword) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(option.keyword).font(.callout.weight(.medium))
                                Text(option.help).font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if found.isEmpty, text.utf8.allSatisfy({ ($0 | 0x20) >= 0x61 && ($0 | 0x20) <= 0x7A || (0x30...0x39).contains($0) }) {
                        Button("Add “\(text)” anyway") { choose(text) }.buttonStyle(.link).padding(12)
                    }
                }
                .padding(.vertical, 6)
            }
        }
        .frame(width: 340, height: 360)
    }
}

struct OptionGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
                .accessibilityAddTraits(.isHeader)
            GlassGroup { VStack(spacing: 0) { content() } }
        }
    }
}

struct OptionRow: View {
    let title: String
    let value: String
    var source: String?
    var isDefault = false
    var isLast = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).fixedSize()
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 2) {
                Text(value)
                    .foregroundStyle(isDefault ? .secondary : .primary)
                    .textSelection(.enabled)
                if let source { Text(source).font(.caption).foregroundStyle(.secondary) }
            }
            .multilineTextAlignment(.trailing)
        }
        .optionRow(isLast: isLast)
        .accessibilityElement(children: .combine)
    }
}

extension View {
    func optionRow(isLast: Bool) -> some View {
        font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .overlay(alignment: .bottom) { if !isLast { Divider().padding(.leading, 12) } }
    }

    /// Small icon buttons at the end of a row.
    fileprivate func rowButtons() -> some View { labelStyle(.iconOnly).buttonStyle(.borderless) }
}

// MARK: File

private struct HostFile: View {
    let model: AppModel
    let host: HostEntry
    @ViewState private var text = ""
    @ViewState private var original = ""

    var body: some View {
        let saved = model.draft?.text(of: host) ?? "", isLocked = !model.canEdit(host)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(model.short(host.file)):\(host.headerLine + 1)").foregroundStyle(.secondary).textSelection(.enabled)
                Spacer()
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: host.file)]) }
                    .buttonStyle(.link)
            }
            .font(.callout)
            GlassGroup {
                CodeEditor(text: $text, isEditable: !isLocked)
                    .frame(height: min(max(CGFloat(text.split(separator: "\n", omittingEmptySubsequences: false).count) * 15 + 36, 120), 460))
            }
            if text != original {
                HStack {
                    Button("Apply", action: apply).glassButton(prominent: true)
                    Button("Revert") { text = original }.glassButton()
                }
            }
        }
        .onChange(of: saved, initial: true) { text = saved; original = saved }
        .onDisappear { if text != original { apply() } }
    }

    private func apply() {
        let new = text
        if model.edit("Edit Text", host, { try $0.setText(new, of: $1) }) { original = new }
    }
}

// MARK: All options

/// What `ssh -G` prints: every option with the value ssh would use now.
private struct AllOptions: View {
    let model: AppModel
    let host: HostEntry
    @ViewState private var settings: [(key: String, values: [String])] = []
    @ViewState private var failure: String?
    @ViewState private var filter = ""

    var body: some View {
        let commands = model.unapprovedCommands
        VStack(alignment: .leading, spacing: 10) {
            if commands.isEmpty {
                Text(model.hasChanges ? "The values ssh would use if you connected now, without your unsaved changes." : "The values ssh would use if you connected now.").font(.callout).foregroundStyle(.secondary)
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle").font(.callout).textSelection(.enabled)
                } else if !settings.isEmpty {
                    PlainTextField(placeholder: "Filter options", text: $filter, onCancel: { filter = "" })
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .liquidGlass(in: Capsule())
                    let shown = settings.filter { filter.isEmpty || $0.key.localizedCaseInsensitiveContains(filter) || $0.values.contains { $0.localizedCaseInsensitiveContains(filter) } }
                    GlassGroup {
                        LazyVStack(spacing: 0) {
                            ForEach(shown, id: \.key) { item in
                                OptionRow(title: item.key, value: item.values.joined(separator: "\n"), isLast: item.key == shown.last?.key)
                            }
                        }
                    }
                }
            } else {
                Text("Your config runs a command to decide some settings. To show the final values, ssh has to run it too:")
                    .font(.callout)
                GlassGroup {
                    Text(commands.joined(separator: "\n\n"))
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(12)
                }
                Button(commands.count == 1 ? "Allow This Command" : "Allow These Commands") { model.approve(commands) }
                    .glassButton()
                Text("ssh already runs this each time you connect to a matching host.").font(.caption).foregroundStyle(.secondary)
            }
        }
        // Again for another host, a changed file, or a new approval.
        .task(id: [host.id, "\(commands.isEmpty)", "\(model.inventory!.config.files.hashValue)"]) {
            guard commands.isEmpty else { return }
            do {
                let result = try await model.effectiveSettings(of: host)
                guard !Task.isCancelled else { return }
                settings = result.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
                failure = nil
            } catch {
                failure = (error as? ConfigRejected)?.message ?? error.localizedDescription
            }
        }
    }
}
