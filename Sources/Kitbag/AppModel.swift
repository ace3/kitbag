import AgentAccess
import AppKit
import RemoteFiles
import SSHConfigKit
import SSHRuntime
import SSHVault
import SwiftUI

/// A top-level host group, shown as one "space" in the sidebar with its own colors.
struct HostSpace: Identifiable, Equatable {
    /// The group's id, or `ungroupedID`.
    let id: String
    var name: String
    /// An SF Symbol name or a single emoji.
    var icon: String
    /// A `Palette` token, used when `themeColors` is empty.
    var color: String
    /// Up to three `#RRGGBB` colors.
    var themeColors: [String] = []
    var themeMode: ThemeMode = .auto
    /// 0 to 100.
    var themeIntensity = 50
    /// 0 to 100.
    var themeGrain = 0

    static let ungroupedID = "ungrouped"

    var groupID: String? { id == Self.ungroupedID ? nil : id }

    private static let themes = [
        ("indigo", ["#8E7CF0", "#C48BE0"]), ("teal", ["#3FB8AF", "#5B9BE6"]), ("orange", ["#F2A65A", "#E8718D"]),
        ("green", ["#6BBF73", "#3FA7B8"]), ("pink", ["#E57FB0", "#B48CF2"]), ("blue", ["#5B8DEF", "#6FC3DF"]),
    ]

    /// Colors follow the group's place in the file; its icon is its first letter.
    init(_ group: HostGroup, index: Int) {
        let theme = Self.themes[index % Self.themes.count]
        let letter = group.name.lowercased().first { $0.isASCII && ($0.isLetter || $0.isNumber) }
        self.init(id: group.id, name: group.name, icon: letter.map { "\($0).circle.fill" } ?? "folder.fill", color: theme.0, themeColors: theme.1)
    }

    init(id: String, name: String, icon: String, color: String, themeColors: [String] = [], themeIntensity: Int = 50) {
        self.id = id
        self.name = name
        self.icon = icon
        self.color = color
        self.themeColors = themeColors
        self.themeIntensity = themeIntensity
    }
}

enum ThemeMode: String {
    case auto, light, dark
}

/// The order gives the first ten their shortcuts, ⌘1 to ⌘0. The sidebar shows them by `PageGroup`.
enum SidebarPage: String, CaseIterable, Identifiable {
    case hosts, knownHosts, keys, vault, secrets, agents, tunnels, doctor, terminal, logins, files, connections, snippets, calculator, disk, overview

    var id: Self { self }

    var title: String {
        switch self {
        case .hosts: "Hosts"
        case .knownHosts: "Known Hosts"
        case .keys: "Keys"
        case .vault: "Vault"
        case .secrets: "Secrets"
        case .agents: "Agents"
        case .tunnels: "Tunnels"
        case .doctor: "Doctor"
        case .terminal: "Terminal"
        case .logins: "Passwords"
        case .files: "Files"
        case .connections: "Connections"
        case .snippets: "Snippets"
        case .calculator: "Calculator"
        case .disk: "Disk Usage"
        case .overview: "Overview"
        }
    }

    var symbol: String {
        switch self {
        case .hosts: "server.rack"
        case .knownHosts: "checkmark.shield"
        case .keys: "key"
        case .vault: "lock.rectangle.stack"
        case .secrets: "curlybraces"
        case .agents: "sparkles"
        case .tunnels: "arrow.left.arrow.right"
        case .doctor: "stethoscope"
        case .terminal: "apple.terminal"
        case .logins: "person.badge.key"
        case .files: "folder"
        case .connections: "externaldrive.connected.to.line.below"
        case .snippets: "text.page"
        case .calculator: "plus.forwardslash.minus"
        case .disk: "chart.pie"
        case .overview: "gauge.with.dots.needle.33percent"
        }
    }
}

/// The pages as the sidebar and the Go menu group them.
enum PageGroup: String, CaseIterable, Identifiable {
    case servers = "Servers", storage = "Storage", security = "Security", tools = "Tools"

    var id: Self { self }

    var pages: [SidebarPage] {
        switch self {
        case .servers: [.hosts, .overview, .terminal, .tunnels, .knownHosts, .doctor]
        case .storage: [.files, .connections, .disk]
        case .security: [.vault, .logins, .secrets, .keys, .agents]
        case .tools: [.snippets, .calculator]
        }
    }
}

enum PanelTab: String {
    case settings, test, file, history, all
}

/// Something that went wrong after a click, shown as an alert.
struct Notice: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

/// The last connection test of a host.
struct TestRun {
    var hops: [ConnectionTest.Hop] = []
    var isRunning = true
    let date = Date()
}

/// Asks for a name, for a new group or a new name for one.
struct NamePrompt: Identifiable {
    let id = UUID()
    let title: String
    let action: String
    var text = ""
    var example = "Name"
    let perform: (String) -> Void
}

enum Sheet: String, Identifiable {
    case newHost, googleCloud, tailscale, review, backups
    var id: Self { self }
}

@Observable
final class AppModel {
    /// The hosts with the unsaved edits applied.
    private(set) var inventory: HostInventory?
    private(set) var loadError: String?
    private var localFindings: [Finding] = []
    private var cloudflareFindings: [Finding] = []
    private(set) var isCheckingCloudflare = false
    private(set) var isOldAppRunning = false

    private(set) var draft: ConfigDraft?
    /// Files with unsaved edits that another program changed meanwhile.
    private(set) var conflicts: [String] = []
    /// What the draft was made from.
    @ObservationIgnored private var loaded: LoadedConfig?
    @ObservationIgnored private var isSaving = false
    @ObservationIgnored weak var undoManager: UndoManager?
    @ObservationIgnored var openWindow: () -> Void = {}
    var sheet: Sheet?
    var prompt: NamePrompt?
    let vault: VaultModel
    let agents: AgentsModel
    let browser: BrowserModel
    var isSettingUpChrome = false
    let terminals = TerminalsModel()
    let tunnels: TunnelsModel
    let servers: ServersModel
    let runs = RunsModel()
    let files: FilesModel
    let snippets: SnippetsModel
    let expander: Expander
    let calculator: CalculatorModel
    let quickCalculator: QuickCalculator
    let quickTerminal: QuickTerminal
    let disk: DiskModel
    /// A key file that needs its passphrase before the vault can take it.
    var lockedKeyFile: String?

    private(set) var spaces: [HostSpace] = []
    var spaceID: String? {
        didSet { if spaceID != oldValue { defaults.set(spaceID, forKey: SettingKey.currentGroup) } }
    }
    var page = SidebarPage.hosts { willSet { if newValue != page { finishEditing(); filter = "" } } }
    private var selectedHostID: String?
    var panelTab = PanelTab.settings { willSet { if newValue != panelTab { finishEditing() } } }
    var filter = ""
    var isSearching = false
    var searchQuery = ""
    var notice: Notice?
    var isSidebarVisible = true
    var isFullScreen = false
    var fullScreenLightsY: CGFloat?

    @ObservationIgnored let defaults = UserDefaults.standard
    let pager = SpacePager()

    /// By alias. Cleared when the files change.
    private(set) var tests: [String: TestRun] = [:]
    @ObservationIgnored private var testTasks: [String: Task<Void, Never>] = [:]
    private(set) var isSigningIn = false
    /// Counts up to make the open page look again.
    private(set) var refreshCount = 0
    private var unlockedFolders: Set<String> = []

    /// The user's own config, except in tests of a debug build.
    @ObservationIgnored let home: String
    @ObservationIgnored let isUserConfig: Bool
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var watchedFolders: Set<String> = []
    @ObservationIgnored private var loadNumber = 0
    @ObservationIgnored private var checkNumber = 0
    @ObservationIgnored private var hasCheckedCloudflare = false

    /// Files in these folders are written by another tool and not meant to be edited by hand. Chosen in Settings.
    var scriptFolders: [String] {
        get {
            access(keyPath: \.scriptFolders)
            return (defaults.stringArray(forKey: SettingKey.managedFolders) ?? []).map { $0.hasPrefix("~/") ? home + $0.dropFirst() : $0 }
        }
        set {
            withMutation(keyPath: \.scriptFolders) {
                defaults.set(Set(newValue).map { $0.hasPrefix(home + "/") ? "~" + $0.dropFirst(home.count) : $0 }.sorted(), forKey: SettingKey.managedFolders)
            }
            draft?.managedFolders = managedFolders
        }
    }
    /// The ones that haven't been unlocked.
    var managedFolders: [String] { scriptFolders.filter { !unlockedFolders.contains($0) } }

    init() {
        var home = NSHomeDirectory()
        #if DEBUG
        if let other = ProcessInfo.processInfo.environment["KITBAG_HOME"] { home = other }
        #endif
        self.home = home
        isUserConfig = home == NSHomeDirectory()
        // Before anything looks for the vault or a setting.
        (hasMoved, moveProblem) = Self.moveFromSSHEditor(home: home, isUser: isUserConfig, defaults: defaults)
        vault = VaultModel(home: home, defaults: defaults)
        agents = AgentsModel(vault: vault, home: home, defaults: defaults)
        browser = BrowserModel(vault: vault, home: home, defaults: defaults)
        files = FilesModel(home: home)
        tunnels = TunnelsModel(defaults: defaults)
        servers = ServersModel(defaults: defaults)
        snippets = SnippetsModel(home: home, defaults: defaults)
        expander = Expander(defaults: defaults)
        calculator = CalculatorModel(home: home, defaults: defaults)
        quickCalculator = QuickCalculator(defaults: defaults)
        quickTerminal = QuickTerminal(defaults: defaults)
        disk = DiskModel(home: home)
        spaceID = defaults.string(forKey: SettingKey.currentGroup)
        browser.showVault = { [weak self] in
            self?.openWindow()
            self?.page = .logins
        }
        files.show = { [weak self] in self?.notice = $0 }
        snippets.show = { [weak self] in self?.notice = $0 }
        calculator.show = { [weak self] in self?.notice = $0 }
        expander.model = self
        quickCalculator.model = self
        quickTerminal.model = self
        terminals.onQuickEmpty = { [weak self] in self?.quickTerminal.hide() }
        terminals.quickWindow = { [weak self] in self?.quickTerminal.window }
        disk.show = { [weak self] in self?.notice = $0 }
        files.connect = { [weak self] in
            guard let self else { throw FileError.failed("Kitbag is quitting.") }
            return switch $0 {
            case .mac: files.mac
            case .server(let alias): try await openFiles(on: alias)
            case .bucket(let bucket): try openBucket(bucket, cleansUp: true)
            case .drive(let drive):
                if let rclone { CloudPlace(drive, tool: rclone) } else { throw FileError.failed("Google Drive and Dropbox need the rclone command. Install it with: brew install rclone") }
            }
        }
        files.findDrives = { [weak self] in try await self?.rclone?.drives() ?? [] }
        vault.onLock.append { [weak self] in self?.files.closeBuckets() }
        vault.onUnlock = { [weak self] in self?.tunnels.vaultOpened(); self?.servers.vaultOpened() }
        tunnels.connect = { [weak self] alias, isUserThere, onTrouble in
            guard let self else { throw CancellationError() }
            return try await openConnection(to: alias, for: "the tunnels through “\(alias)”", isUserThere: isUserThere, onTrouble: onTrouble)
        }
        servers.show = { [weak self] in self?.notice = $0 }
        servers.connect = { [weak self] alias, isUserThere in
            guard let self else { throw CancellationError() }
            return try await openConnection(to: alias, for: "a look at “\(alias)”", isUserThere: isUserThere)
        }
        runs.prepare = { [weak self] in await self?.waysToRun(on: $0) ?? [:] }
        tunnels.listPorts = { [weak self] in try await self?.ports(of: $0) ?? [] }
        agents.savedHosts = { [weak self] in Set(self?.loaded?.config.aliases ?? []) }
        agents.findTarget = { [weak self] in
            guard let self else { throw AgentError("Kitbag is quitting.") }
            return try await target(of: $0)
        }
    }

    /// Whether this start copied the data of SSH Editor, as the app was called before 1.7.
    @ObservationIgnored private let hasMoved: Bool
    /// Why it couldn't. The app must not go on then: it would look as if there were no vault.
    @ObservationIgnored let moveProblem: String?

    private static func moveFromSSHEditor(home: String, isUser: Bool, defaults: UserDefaults) -> (hasMoved: Bool, problem: String?) {
        let isNeeded = DataMove.isNeeded(home: home)
        if isNeeded, isUser, !NSRunningApplication.runningApplications(withBundleIdentifier: "io.github.ace3.ssheditor").isEmpty {
            return (false, "SSH Editor is open and could change its data meanwhile. Quit it, also in the menu bar, then open Kitbag again.")
        }
        do {
            try DataMove.copyFiles(home: home)
        } catch {
            return (false, "Nothing was changed. \(error.localizedDescription)")
        }
        if isUser, let domain = Bundle.main.bundleIdentifier { DataMove.copySettings(to: defaults, domain: domain) }
        return (isNeeded, nil)
    }

    /// Once, after the data was copied. Chrome, agents and other Macs still know the old app.
    func explainMove() {
        guard hasMoved else { return }
        var parts = ["Your data and settings were copied. SSH Editor and its data are still there; move them to the Trash when you no longer need them."]
        if agents.isOn { parts.append("Set up your agents again on the Agents page.") }
        if browser.isOn { parts.append("Load the Chrome extension again, under Passwords › Fill in Chrome….") }
        if vault.place != .off { parts.append("Update your other Macs to Kitbag too.") }
        notice = Notice(title: "SSH Editor Is Now Kitbag", message: parts.joined(separator: "\n\n"))
    }

    /// Agents and Chrome need the app while its window is closed.
    var staysInMenuBar: Bool { agents.isOn || browser.isOn || quickCalculator.shortcut.hotKey != nil || quickTerminal.shortcut.hotKey != nil || expander.worksInOtherApps || !tunnels.wanted.isEmpty }

    // MARK: Loading

    /// Reads the config again. Unsaved edits are kept.
    func reload() async {
        guard !isSaving else { return }
        loadNumber += 1
        let number = loadNumber, home = home, path = configPath
        let result = await Task.detached { Result { try LoadedConfig(rootPath: path, home: home) } }.value
        // A newer read may have finished first.
        guard number == loadNumber, !isSaving else { return }
        isOldAppRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: "org.hejki.osx.sshce").isEmpty
        switch result {
        case .failure(let error):
            loadError = error.localizedDescription
        case .success(let new):
            loadError = nil
            watch(new.config.folders.union(["\(home)/.ssh"]))
            let isSame = loaded?.config.files == new.config.files && loaded?.config.includes == new.config.includes
            if !isSame { tests = tests.filter(\.value.isRunning) }
            if let draft, !draft.isEmpty {
                guard let moved = draft.rebased(onto: new.config), let inventory = try? HostInventory(moved.config()) else {
                    // The edits stay on the version they were made on. Saving that is refused.
                    conflicts = draft.documents.keys.filter { draft.base.document(at: $0) != new.config.document(at: $0) }.sorted()
                    return
                }
                conflicts = []
                loaded = new
                if !isSame {
                    clearUndo()
                    use(moved, inventory)
                }
            } else {
                conflicts = []
                loaded = new
                // An unchanged config keeps its views as they are.
                if !isSame || draft == nil {
                    clearUndo()
                    use(ConfigDraft(new.config, managedFolders: managedFolders), HostInventory(new.config))
                }
            }
            checkLocally()
            // Only what is saved: ssh doesn't know anything else.
            if !isSame || !hasReadForwards {
                hasReadForwards = true
                tunnels.use(HostInventory(new.config).hosts.filter { !$0.isDisabled }.flatMap { host in PortForward.own(of: host, in: new.config).map { HostForward(alias: host.alias, forward: $0) } })
            }
        }
    }
    @ObservationIgnored private var hasReadForwards = false

    var configPath: String { "\(home)/.ssh/config" }

    /// Looks for problems in the hosts as they are shown, with unsaved edits.
    private func checkLocally() {
        guard let inventory else { return }
        checkNumber += 1
        let number = checkNumber
        Task {
            let findings = await Task.detached { Doctor(inventory).localFindings() }.value
            if number == checkNumber, findings != localFindings { localFindings = findings }
        }
    }

    // MARK: Editing

    var hasChanges: Bool { draft?.isEmpty == false }

    private func use(_ draft: ConfigDraft, _ inventory: HostInventory) {
        let old = selectedHostID.flatMap { self.inventory?.host(id: $0) }
        self.draft = draft
        self.inventory = inventory
        // A renamed host is still at the same place.
        if let old, inventory.host(id: old.id) == nil {
            let same = inventory.hosts.first { $0.file == old.file && $0.headerLine == old.headerLine && $0.isDisabled == old.isDisabled }
            selectedHostID = (same ?? inventory.hosts.first { $0.alias == old.alias })?.id
        }
        updateSpaces(inventory)
        checkLocally()
    }

    /// Ends typing in a field, which keeps what was typed.
    func finishEditing() {
        guard let window = NSApp?.keyWindow, window.firstResponder is NSTextView else { return }
        window.makeFirstResponder(nil)
    }

    /// Makes an unsaved change that can be undone. On an error nothing changes and an alert explains it.
    @discardableResult
    func edit(_ name: String, _ change: (inout ConfigDraft) throws -> Void) -> Bool {
        guard let old = draft else { return false }
        do {
            var new = old
            try change(&new)
            guard new.documents != old.documents else { return true }
            let inventory = HostInventory(try new.config())
            registerUndo(to: old, name)
            use(new, inventory)
            return true
        } catch {
            notice = Notice(title: "Can’t \(name)", message: explain(error))
            return false
        }
    }

    /// The same for one host, looked up again because an edit just before may have moved its lines.
    @discardableResult
    func edit(_ name: String, _ host: HostEntry, _ change: (inout ConfigDraft, HostEntry) throws -> Void) -> Bool {
        guard let host = inventory?.host(id: host.id) else { return false }
        return edit(name) { try change(&$0, host) }
    }

    private func registerUndo(to draft: ConfigDraft, _ name: String) {
        undoManager?.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                guard let current = model.draft, let inventory = try? HostInventory(draft.config()) else { return }
                model.registerUndo(to: current, name)
                model.use(draft, inventory)
            }
        }
        undoManager?.setActionName(name)
    }

    /// Earlier states belong to a version of the files that is gone.
    private func clearUndo() { undoManager?.removeAllActions(withTarget: self) }

    /// Forgets every unsaved edit and shows what is on disk.
    func discardChanges() async {
        finishEditing()
        draft = nil
        conflicts = []
        await reload()
    }

    func canEdit(_ host: HostEntry) -> Bool { !host.isDisabled && !isManaged(host) }
    func isManaged(_ host: HostEntry) -> Bool { isManaged(host.file) }
    func isManaged(_ path: String) -> Bool { draft?.isManaged(path) == true }
    func isWrittenByScript(_ host: HostEntry) -> Bool { scriptFolders.contains { host.file.hasPrefix($0 + "/") } }

    /// Lets a script's files be edited until the app quits.
    func unlock(_ host: HostEntry) {
        unlockedFolders.formUnion(scriptFolders.filter { host.file.hasPrefix($0 + "/") })
        draft?.managedFolders = managedFolders
    }

    func setOption(_ keyword: String, index: Int = 0, to text: String, of host: HostEntry) -> Bool {
        edit(text.isEmpty ? "Remove \(keyword)" : "Set \(keyword)", host) { try $0.setOption(keyword, index: index, to: text, of: $1) }
    }

    func setNames(_ text: String, of host: HostEntry) -> Bool {
        edit("Rename Host", host) { try $0.setNames(text.split(whereSeparator: \.isWhitespace).map(String.init), of: $1) }
    }

    func addHost(_ name: String, options: [(String, String)], group: String?) -> Bool {
        guard edit("Add Host", { try $0.addHost(name, options: options, group: group) }) else { return false }
        host(named: name).map(show)
        return true
    }

    /// All of them as one change. A name that is taken gets a number.
    func addHosts(_ hosts: [(name: String, options: [(String, String)])], group: String?) -> Bool {
        var used = Set(inventory?.hosts.flatMap { [$0.alias] + $0.otherNames } ?? []), first: String?
        let isDone = edit(hosts.count == 1 ? "Add Host" : "Add Hosts") { draft in
            for host in hosts {
                var name = host.name, number = 2
                while !used.insert(name).inserted { name = "\(host.name)-\(number)"; number += 1 }
                first = first ?? name
                try draft.addHost(name, options: host.options, group: group)
            }
        }
        if isDone { first.flatMap(host(named:)).map(show) }
        return isDone
    }

    func duplicate(_ host: HostEntry) {
        finishEditing()
        let used = Set(inventory?.hosts.flatMap { [$0.alias] + $0.otherNames } ?? [])
        var name = "\(host.alias)-copy", number = 2
        while used.contains(name) { name = "\(host.alias)-copy-\(number)"; number += 1 }
        if edit("Duplicate Host", host, { try $0.duplicate($1, as: name) }) { self.host(named: name).map(show) }
    }

    func remove(_ host: HostEntry) {
        finishEditing()
        edit("Delete Host", host) { try $0.remove($1) }
    }

    func setDisabled(_ isDisabled: Bool, _ host: HostEntry) {
        finishEditing()
        let wasSelected = selectedHostID == host.id
        guard edit(isDisabled ? "Turn Off Host" : "Turn On Host", host, { try $0.setDisabled(isDisabled, $1) }) else { return }
        if wasSelected { selectedHostID = inventory?.hosts.first { $0.alias == host.alias && $0.isDisabled == isDisabled }?.id }
    }

    func move(_ host: HostEntry, toGroup group: String?, before other: HostEntry? = nil) {
        finishEditing()
        edit("Move Host", host) { draft, host in
            try draft.move(host, toGroup: group, before: other.flatMap { inventory?.host(id: $0.id) })
        }
    }

    func apply(_ fix: Finding.Fix) {
        edit("Fix") { draft in
            switch fix {
            case .liftInclude(let file, let line): try draft.liftInclude(file: file, line: line)
            case .addInclude(let pattern): try draft.addInclude(pattern)
            case .removeLine(let file, let line): try draft.removeLine(file: file, line: line)
            case .acceptNewKeys(let ids):
                for id in ids { if let host = inventory?.host(id: id) { try draft.setOption("StrictHostKeyChecking", to: "accept-new", of: host) } }
            }
        }
    }

    // MARK: Groups

    func promptForGroup(in parent: String?) {
        prompt = NamePrompt(title: parent.flatMap { inventory?.group(id: $0)?.name }.map { "New Group in “\($0)”" } ?? "New Group", action: "Add") { [weak self] name in
            guard let self else { return }
            var id: String?
            if edit("Add Group", { id = try $0.addGroup(name, parent: parent) }), parent == nil, let id {
                page = .hosts
                pager.show(id, model: self)
            }
        }
    }

    func promptToRename(group id: String) {
        guard let group = inventory?.group(id: id) else { return }
        prompt = NamePrompt(title: "Rename “\(group.name)”", action: "Rename", text: group.name) { [weak self] name in
            self?.edit("Rename Group") { try $0.renameGroup(id, to: name) }
        }
    }

    func removeGroup(_ id: String) { edit("Delete Group") { try $0.removeGroup(id) } }

    /// Every group with its path, in file order.
    var groupChoices: [(id: String, title: String)] {
        var choices: [(id: String, title: String)] = []
        func add(_ groups: [HostGroup]) {
            for group in groups where !choices.contains(where: { $0.id == group.id }) {
                choices.append((group.id, groupTitle(group.id)))
                add(inventory?.subgroups(of: group.id) ?? [])
            }
        }
        add(inventory?.topLevelGroups ?? [])
        return choices
    }

    func groupTitle(_ id: String?) -> String { id.flatMap { inventory?.path(toGroup: $0).map(\.name).joined(separator: " › ") } ?? "Ungrouped" }

    /// Written in full, because apps started from the Dock don't get Homebrew's `PATH`.
    static var cloudflaredPath: String {
        ["/opt/homebrew/bin/cloudflared", "/usr/local/bin/cloudflared"].first(where: FileManager.default.isExecutableFile) ?? "/opt/homebrew/bin/cloudflared"
    }

    // MARK: Saving

    /// Talks to ssh with copies of the files, and writes the real ones only in `save`.
    private func makeStore() async throws -> ConfigStore {
        let path = configPath, home = home, managed = managedFolders, backups = backupFolder
        return try await Task.detached { try ConfigStore(rootPath: path, home: home, backupFolder: backups, reader: SSHSettingsReader(), managedFolders: managed) }.value
    }

    func plan() async throws -> SavePlan? {
        guard let draft, let loaded, !draft.isEmpty else { return nil }
        let approved = Set(defaults.stringArray(forKey: SettingKey.approvedCommands) ?? [])
        return try await makeStore().plan(draft.documents, from: loaded, approvedCommands: approved)
    }

    /// Hosts the save changes although nobody edited them.
    func sideEffects(of plan: SavePlan) -> [String] {
        guard let draft, let new = try? draft.config() else { return plan.affectedHosts.sorted() }
        return plan.affectedHosts.subtracting(ConfigSet.editedHosts(from: draft.base, to: new)).sorted()
    }

    /// The person has seen every host the plan affects.
    func save(_ plan: SavePlan) async throws {
        isSaving = true
        defer { isSaving = false }
        _ = try await makeStore().save(plan, confirmedHosts: plan.affectedHosts)
        clearUndo()
        draft = nil
        conflicts = []
        isSaving = false
        await reload()
    }

    var backupFolder: URL { URL(fileURLWithPath: home).appending(path: "Library/Application Support/Kitbag/Backups") }

    /// The host's text on disk, without unsaved edits; `nil` if it isn't saved under this name.
    func savedText(of host: HostEntry) -> String? {
        guard let base = draft?.base, let saved = HostInventory(base).hosts.first(where: { $0.alias == host.alias && $0.file == host.file && !$0.isDisabled }) else { return nil }
        return ConfigDraft(base).text(of: saved)
    }

    func history(of host: HostEntry) async throws -> [HostVersion] {
        guard let saved = savedText(of: host) else { return [] }
        return try await makeStore().history(of: host.alias, in: host.file, current: saved)
    }

    func backups() async throws -> [Backup] { try await makeStore().listBackups() }

    /// Puts a backup's files in the draft, to be reviewed and saved like any edit.
    func restore(_ backup: Backup) async {
        do {
            let documents = try await makeStore().documents(of: backup)
            if edit("Restore Backup", { try $0.replace(documents) }) {
                if hasChanges { sheet = .review } else { notice = Notice(title: "Nothing to Restore", message: "Your files are already the same as this backup.") }
            }
        } catch {
            notice = Notice(title: "Can’t Restore This Backup", message: explain(error))
        }
    }

    func review() {
        finishEditing()
        guard conflicts.isEmpty else {
            notice = Notice(title: "Your Changes Can’t Be Saved", message: "Another program changed \(conflicts.map(short).joined(separator: ", ")) after you started editing. Discard your changes to see the new version, then make them again.")
            return
        }
        if hasChanges { sheet = .review }
    }

    func explain(_ error: Error) -> String {
        switch error {
        case ConfigEditError.nameInUse(let name): "Another host is already called “\(name)”."
        case ConfigEditError.invalidValue(let value) where value.trimmingCharacters(in: .whitespaces).isEmpty: "It can’t be empty."
        case ConfigEditError.invalidValue(let value) where value.contains("\n"): "The text has to be one Host section, starting with a Host line."
        case ConfigEditError.invalidValue(let value): "“\(value)” isn’t allowed here."
        case ConfigEditError.notFound(let name): "“\(name)” is no longer in the file."
        case ConfigEditError.notLoaded(let file): "\(short(file)) was only just included. Save first, then edit its hosts."
        case ConfigEditError.staleBlock, ConfigEditError.notAHost: "The file changed underneath. Try again."
        case ConfigSaveError.managed(let files): "A script writes \(files.map(short).joined(separator: ", ")). Editing it here could stop that script from working."
        case ConfigSaveError.changedOnDisk(let files): "Another program changed \(files.map(short).joined(separator: ", ")) a moment ago. Nothing was saved."
        case ConfigSaveError.invalid(let message): "ssh rejects it: \(message)"
        case ConfigSaveError.unconfirmedHosts(let hosts): "It would also change \(hosts.joined(separator: ", "))."
        case ConfigSaveError.unapprovedCommands: "ssh would have to run a command that you haven’t allowed yet."
        case ConfigSaveError.writeFailed(let path, let reason): "\(short(path)) couldn’t be written: \(reason)"
        case BackupError.damaged(let path): "The stored copy of \(short(path)) is damaged."
        default: error.localizedDescription
        }
    }

    private func watch(_ folders: Set<String>) {
        guard folders != watchedFolders else { return }
        watchedFolders = folders
        watcher = FolderWatcher(folders) { [weak self] in
            Task { @MainActor in await self?.reload() }
        }
    }

    private func updateSpaces(_ inventory: HostInventory) {
        var spaces = inventory.topLevelGroups.enumerated().map { HostSpace($1, index: $0) }
        if spaces.isEmpty || !inventory.hosts(inGroup: nil).isEmpty {
            spaces.append(HostSpace(id: HostSpace.ungroupedID, name: spaces.isEmpty ? "All Hosts" : "Ungrouped", icon: "tray.fill", color: "gray", themeIntensity: 20))
        }
        // The user's order first; new groups after it, in file order.
        let order = defaults.stringArray(forKey: SettingKey.groupOrder) ?? []
        func place(_ index: Int) -> Int { order.firstIndex(of: spaces[index].id) ?? order.count + index }
        self.spaces = spaces.indices.sorted { place($0) < place($1) }.map { spaces[$0] }
        if currentSpace == nil { spaceID = self.spaces.first?.id }
    }

    // MARK: Hosts

    var currentSpace: HostSpace? { spaceID.flatMap(space(withID:)) }

    func space(withID id: String) -> HostSpace? { spaces.first { $0.id == id } }

    func space(of host: HostEntry) -> HostSpace? {
        space(withID: host.groupID.flatMap { inventory?.path(toGroup: $0).first?.id } ?? HostSpace.ungroupedID)
    }

    /// The selected host, while its group is the one on screen.
    var selectedHost: HostEntry? {
        guard let host = selectedHostID.flatMap({ inventory?.host(id: $0) }), space(of: host)?.id == spaceID else { return nil }
        return host
    }

    func select(_ host: HostEntry?) {
        if host?.id != selectedHostID { finishEditing() }
        selectedHostID = host?.id
    }

    /// Goes to a host wherever it is.
    func show(_ host: HostEntry) {
        finishEditing()
        page = .hosts
        filter = ""
        selectedHostID = host.id
        if let id = space(of: host)?.id, id != spaceID { pager.show(id, model: self) }
    }

    func host(named name: String) -> HostEntry? {
        let found = inventory?.hosts.filter { $0.alias == name || $0.otherNames.contains(name) } ?? []
        return found.first { !$0.isDisabled } ?? found.first
    }

    /// A group and the ones inside it, each with its name as a path and its hosts.
    struct Section: Identifiable {
        let id: String
        let title: String
        let rows: [(host: HostEntry, depth: Int)]

        var groupID: String? { id == HostSpace.ungroupedID ? nil : id }
    }

    func sections(of space: HostSpace) -> [Section] {
        guard let inventory else { return [] }
        guard let root = space.groupID else { return [Section(id: space.id, title: space.name, rows: inventory.hosts(inGroup: nil))] }
        var sections: [Section] = []
        func add(_ group: HostGroup, _ path: [String]) {
            let rows = inventory.hosts(inGroup: group.id), children = inventory.subgroups(of: group.id)
            // A group that only holds other groups shows up in their titles.
            if !rows.isEmpty || children.isEmpty { sections.append(Section(id: group.id, title: path.joined(separator: " › "), rows: rows)) }
            for child in children { add(child, group.id == root ? [child.name] : path + [child.name]) }
        }
        if let group = inventory.group(id: root) { add(group, [group.name]) }
        return sections
    }

    /// Every host that ssh knows and that is turned on, by group.
    func hostSections(matching query: String) -> [(id: String, title: String, hosts: [String])] {
        let query = query.trimmingCharacters(in: .whitespaces), found = query.isEmpty ? nil : inventory.map { Set($0.search(query).map(\.id)) }
        return spaces.flatMap { space in
            sections(of: space).compactMap { section in
                let hosts = section.rows.map(\.host).filter { !$0.isDisabled && found?.contains($0.id) != false }.map(\.alias)
                return hosts.isEmpty ? nil : (section.id, section.title == space.name ? space.name : "\(space.name) › \(section.title)", hosts)
            }
        }
    }

    func hostCount(in space: HostSpace) -> Int { sections(of: space).reduce(0) { $0 + $1.rows.count } }

    /// A path as people write it.
    func short(_ path: String) -> String { path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path }

    // MARK: Connecting

    /// The chosen terminal, or iTerm when it is installed.
    var terminalApp: TerminalApp {
        get {
            access(keyPath: \.terminalApp)
            if let choice = defaults.string(forKey: SettingKey.terminalApp).flatMap(TerminalApp.init) { return choice }
            return Self.isInstalled(.iTerm) ? .iTerm : .terminal
        }
        set { withMutation(keyPath: \.terminalApp) { defaults.set(newValue.rawValue, forKey: SettingKey.terminalApp) } }
    }

    static func isInstalled(_ app: TerminalApp) -> Bool { app.bundleID.map { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil } ?? true }

    func connect(_ host: HostEntry) {
        finishEditing()
        guard canConnect(to: host.alias) else { return }
        // No other terminal can have a key that asks before each use.
        let app = guardedKey(of: host) == nil ? terminalApp : .builtIn
        if app == .builtIn { return openTerminal(host.alias) }
        Task {
            do {
                try await Connector.connect(to: host.alias, in: app)
            } catch ConnectError.notPermitted {
                notice = Notice(title: "Kitbag Can’t Control \(app.title)", message: "Allow it in System Settings > Privacy & Security > Automation, then connect again.")
            } catch ConnectError.unsafeName(let name) {
                notice = Notice(title: "Can’t Connect to “\(name)”", message: "The name has characters that aren’t safe to send to a terminal. Rename the host, or connect by hand.")
            } catch CommandError.timedOut {
                notice = Notice(title: "\(app.title) Didn’t Answer", message: "Check whether macOS is asking for permission, then connect again.")
            } catch {
                var message = error.localizedDescription
                if case ConnectError.failed(let reason) = error { message = reason }
                notice = Notice(title: "Couldn’t Open \(app.title)", message: message)
            }
        }
    }

    private func canConnect(to alias: String) -> Bool {
        guard let message = whyNoConnection(to: alias) else { return true }
        notice = Notice(title: "Can’t Connect to “\(alias)”", message: message)
        return false
    }

    private func whyNoConnection(to alias: String) -> String? {
        if loaded?.config.aliases.contains(alias) == true { return nil }
        return switch host(named: alias) {
        case nil: "It is no longer in your SSH config."
        case let host? where host.isDisabled: "The host is turned off. Turn it on and save first."
        default: "ssh only knows saved hosts. Review and save your changes first."
        }
    }

    /// Shows the host on the right of the Files page, next to this Mac.
    func browseFiles(_ alias: String) {
        finishEditing()
        guard canConnect(to: alias) else { return }
        page = .files
        files.start()
        files.open(.server(alias), in: files.right)
    }

    /// Where it is shown already, or on the right.
    func openFiles(_ spot: FileSpot) {
        page = .files
        files.start()
        if ![files.left, files.right].contains(where: { $0.spot == spot }) { files.open(spot, in: files.right) }
    }

    /// The hosts that ssh knows, for the menus of the Files page.
    var fileHosts: [String] { inventory?.hosts.filter { !$0.isDisabled }.map(\.alias) ?? [] }

    /// `nil` if it isn't installed.
    var rclone: Rclone? { Rclone.program.map { Rclone(program: $0) } }

    /// The key stays in memory for as long as the Files page uses the bucket.
    func openBucket(_ bucket: Bucket, keys: S3Keys? = nil, cleansUp: Bool = false) throws -> S3Place {
        guard let program = S3Store.program else { throw FileError.failed("Buckets need the aws command. Install it with: brew install awscli") }
        let keys = try keys ?? bucket.secret.map(vault.keys)
        let place = S3Place(bucket.account, keys: keys, program: program, ledger: "\(home)/Library/Application Support/Kitbag/uploads.json")
        if cleansUp { Task { await place.cancelOldUploads() } }
        return place
    }

    /// A connection for the Files page. A key that asks before each use is approved here, once for the connection.
    private func openFiles(on alias: String) async throws -> SFTPPlace {
        try await reach(alias, for: "the files of “\(alias)”") { target, agent in
            // Long enough to sign in to Cloudflare in the browser.
            try await SFTPPlace.connect(alias, target.sftpArguments(agent: agent), timeout: .seconds(150))
        }
    }

    /// Finds where ssh would go, gets the keys that ask before each use approved for `purpose`, and lends them to `body`.
    /// Those in `approved`, by name, were already.
    private func reach<T>(_ alias: String, for purpose: String, approved: Set<String> = [], check: (RemoteTarget, [VaultItem]) async throws -> Void = { _, _ in }, _ body: (RemoteTarget, String?) async throws -> T) async throws -> T {
        if let message = whyNoConnection(to: alias) { throw FileError.failed(message) }
        do {
            let target = try await RemoteTarget.find(alias, configPath: isUserConfig ? nil : configPath, home: home)
            let keys = vault.keys(at: target.keyFiles)
            try await check(target, keys)
            var agent: PrivateAgent?
            if let key = keys.first(where: \.asksFirst) {
                let isAllowed = if approved.contains(key.name) { true } else { await UserCheck.isPresent("use the key “\(key.name)” for \(purpose)") }
                guard isAllowed else { throw FileError.failed("You didn’t allow the key “\(key.name)”.") }
                agent = try await PrivateAgent(with: keys, lifetime: .seconds(180))
            }
            let result: Result<T, Error>
            do { result = .success(try await body(target, agent?.socket)) } catch { result = .failure(error) }
            await agent?.stop()
            return try result.get()
        } catch let error as ConfigRejected { throw FileError.failed("ssh can’t use this host: \(error.message)") }
    }

    // MARK: Connections in the background

    /// Never opens a browser or asks for a key by itself: the user may be elsewhere, long after they asked for it.
    private func openConnection(to alias: String, for purpose: String, isUserThere: Bool, onTrouble: @escaping @Sendable (String) -> Void = { _ in }) async throws -> ServerConnection {
        if vault.phase == .locked, let host = host(named: alias) {
            // Keys expire in the agent without a word.
            await vault.refresh()
            if needsVault(host) { throw ServerLink.Pause(state: .needsVault) }
        }
        return try await reachServer(alias, for: purpose, check: { target, keys in
            for place in target.cloudflare {
                guard let access = CloudflareAccess(program: place.program) else { throw ServerFailure(message: "\(place.program) isn’t there. Install it with: brew install cloudflared", isTemporary: false) }
                switch await access.status(of: place.hostname) {
                case .signInNeeded: throw ServerLink.Pause(state: .needsSignIn(place))
                case .unreachable(let reason): throw ServerFailure(message: reason, isTemporary: true)
                case .signedIn, .notProtected, .missingProgram, .unknown: break
                }
            }
            if !isUserThere, let key = keys.first(where: \.asksFirst) { throw ServerLink.Pause(state: .needsApproval(key.name)) }
        }) { try await ServerConnection.open($0, agent: $1, onTrouble: onTrouble) }
    }

    private func reachServer<T>(_ alias: String, for purpose: String, approved: Set<String> = [], check: (RemoteTarget, [VaultItem]) async throws -> Void = { _, _ in }, _ body: (RemoteTarget, String?) async throws -> T) async throws -> T {
        do { return try await reach(alias, for: purpose, approved: approved, check: check, body) } catch let error as FileError { throw ServerFailure(message: FileError.explain(error), isTemporary: false) }
    }

    private func ports(of alias: String) async throws -> [ListeningPort] {
        try await reachServer(alias, for: "a look at the ports of “\(alias)”") { try await ListeningPorts.on($0, agent: $1) }
    }

    /// Opens the browser, and goes on once Cloudflare has confirmed.
    func signIn(to place: CloudflareSignIn, then goOn: @escaping () -> Void) {
        guard !isSigningIn, let access = CloudflareAccess(program: place.program) else { return }
        isSigningIn = true
        Task {
            let isDone = (try? await access.signIn(to: place.hostname)) == true
            isSigningIn = false
            if isDone { goOn() } else { notice = Notice(title: "Not Signed In", message: "Cloudflare didn’t confirm a sign-in to \(place.hostname).") }
        }
    }

    // MARK: Overview

    func showOverview(of alias: String) {
        finishEditing()
        guard canConnect(to: alias) else { return }
        (servers.tab, servers.selected, page) = (.servers, alias, .overview)
        servers.watch(alias)
    }

    /// How to run a command on each host. A key that asks before each use is approved once for all of them.
    private func waysToRun(on aliases: [String]) async -> [String: Result<RunsModel.Way, Error>] {
        await vault.refresh()
        let configPath = isUserConfig ? nil : configPath
        var targets: [String: RemoteTarget] = [:], ways: [String: Result<RunsModel.Way, Error>] = [:], users: [String: [String]] = [:]
        for alias in aliases {
            if let message = whyNoConnection(to: alias) { ways[alias] = .failure(ServerFailure(message: message, isTemporary: false)); continue }
            if vault.phase == .locked, let host = host(named: alias), needsVault(host) { ways[alias] = .failure(ServerFailure(message: "Its key is in the vault. Unlock it first.", isTemporary: false)); continue }
            do {
                let target = try await RemoteTarget.find(alias, configPath: configPath, home: home)
                targets[alias] = target
                if let key = vault.keys(at: target.keyFiles).first(where: \.asksFirst) { users[key.name, default: []].append(alias) }
            } catch { ways[alias] = .failure(ServerFailure(message: (error as? ConfigRejected)?.message ?? explain(error), isTemporary: false)) }
            if Task.isCancelled { return ways }
        }
        var approved: Set<String> = []
        for (key, hosts) in users.sorted(by: { $0.key < $1.key }) {
            if await UserCheck.isPresent("use the key “\(key)” to run a command on \(hosts.count == 1 ? "“\(hosts[0])”" : "\(hosts.count) hosts")") { approved.insert(key) } else {
                for host in hosts { ways[host] = .failure(ServerFailure(message: "You didn’t allow the key “\(key)”.", isTemporary: false)); targets[host] = nil }
            }
        }
        for (alias, target) in targets {
            ways[alias] = .success(.init(jump: target.hops.first) { [self, approved] command in
                try await reachServer(alias, for: "a command on “\(alias)”", approved: approved, check: { target, _ in try await checkCloudflare(target) }) { target, agent in
                    let words = target.arguments(running: command, agent: agent, keepsAlive: true)
                    do { return try await CommandRunner.run(words[0], Array(words.dropFirst()), timeout: .seconds(3600), stopsWhenCanceled: true, limit: 200_000) } catch CommandError.timedOut { throw ServerFailure(message: "Not done after an hour, so Kitbag stopped waiting.", isTemporary: false) }
                }
            })
        }
        return ways
    }

    /// `cloudflared` would open the browser by itself.
    private func checkCloudflare(_ target: RemoteTarget) async throws {
        for place in target.cloudflare { if case .signInNeeded? = await CloudflareAccess(program: place.program)?.status(of: place.hostname) { throw ServerFailure(message: "Cloudflare wants you to sign in to \(place.hostname) first. Use Test in the host’s panel.", isTemporary: false) } }
    }

    func showPorts(of alias: String?) {
        if let alias { finishEditing(); guard canConnect(to: alias) else { return } }
        tunnels.tab = .ports
        page = .tunnels
        tunnels.showPorts(of: alias)
    }

    /// Writes a tunnel into the host's section, as an unsaved edit like any other.
    func addToConfig(_ item: HostForward) {
        guard let host = host(named: item.alias) else { return }
        let line = item.forward.configLine, count = draft?.ownOptions(of: host).count { $0.key == line.keyword.lowercased() } ?? 0
        if edit("Add Port Forward", host, { try $0.setOption(line.keyword, index: count, to: line.value, of: $1) }) { review() }
    }

    /// Connects on the Terminal page, or in the window over every app. With `task`, only that runs there.
    /// `waiting` is offered there once the server is ready.
    func openTerminal(_ alias: String, at place: TerminalPlace = .newTab(), waiting: TerminalSession.Waiting? = nil, task: TerminalSession.RemoteTask? = nil) {
        let group = terminals.group(for: place)
        if !group.isQuick { finishEditing() }
        guard canConnect(to: alias) else {
            // The reason is in the main window.
            if group.isQuick { openWindow() }
            return
        }
        let configPath = isUserConfig ? nil : configPath, home = home, endsWhenSilent = endsWhenSilent(alias)
        Task {
            var agent: PrivateAgent?
            if vault.items.contains(where: \.asksFirst) {
                do {
                    // Also finds the keys of the hosts on the way.
                    let keys = vault.keys(at: try await RemoteTarget.find(alias, configPath: configPath, home: home).keyFiles)
                    if let key = keys.first(where: \.asksFirst) {
                        guard await UserCheck.isPresent("use the key “\(key.name)” to connect to “\(alias)”") else { return }
                        agent = try await PrivateAgent(with: keys, lifetime: .seconds(120))
                    }
                } catch {
                    notice = Notice(title: "Can’t Connect to “\(alias)”", message: (error as? ConfigRejected)?.message ?? explain(error))
                    if group.isQuick { openWindow() }
                    return
                }
            }
            let keeper = task == nil ? keeper(of: alias) : nil
            terminals.open(alias, TerminalCommand.arguments(for: alias, configPath: configPath, keeper: keeper, command: task?.command, agent: agent?.socket, endsWhenSilent: endsWhenSilent), keeper: keeper, task: task, agent: agent, home: home, at: place, waiting: waiting)
            showTerminals(group)
        }
    }

    /// Whether Kitbag makes ssh give up on a server that stops answering. Not if the config already says how long to wait.
    private func endsWhenSilent(_ alias: String) -> Bool {
        guard defaults.bool(forKey: SettingKey.terminalEndsSilent), let config = loaded?.config else { return false }
        return !config.decides("ServerAliveInterval", for: alias)
    }

    /// Brings a terminal to the front, such as after a click on its notification.
    func showTerminal(_ id: UUID) {
        guard let session = terminals.sessions.first(where: { $0.id == id }), let group = terminals.group(of: session) else { return openWindow() }
        group.select(session)
        if !group.isQuick { openWindow() }
        showTerminals(group)
    }

    private func showTerminals(_ group: TerminalGroup) { if group.isQuick { quickTerminal.show() } else { page = .terminal } }

    /// Shows a terminal, wherever it is.
    func show(_ session: TerminalSession) {
        guard let group = terminals.group(of: session) else { return }
        group.select(session)
        showTerminals(group)
    }

    /// In `folder`, or where the open tab is.
    func openLocalTerminal(folder: String? = nil, at place: TerminalPlace = .newTab(), waiting: TerminalSession.Waiting? = nil) {
        let group = terminals.group(for: place)
        if !group.isQuick { finishEditing() }
        let current = place.session ?? group.selected
        terminals.openLocal(folder: folder ?? current.flatMap { $0.isLocal ? $0.screen.folder : nil } ?? home, home: home, at: place, waiting: waiting)
        showTerminals(group)
    }

    func openAgain(_ session: TerminalSession) { session.isLocal ? openLocalTerminal(at: .again(session)) : openTerminal(session.alias, at: .again(session), task: session.task) }

    /// Another tab for what the open one shows, or for this Mac.
    func openSameTerminal(in group: TerminalGroup? = nil) {
        let group = group ?? terminals.main, place = TerminalPlace.newTab(isQuick: group.isQuick)
        if group.isQuick || page == .terminal, let session = group.selected, !session.isLocal { openTerminal(session.alias, at: place) } else { openLocalTerminal(at: place) }
    }

    /// A second one for what the open pane shows, next to it.
    func splitTerminal(_ axis: PaneAxis, in group: TerminalGroup) {
        guard let session = group.selected else { return }
        if session.isLocal { openLocalTerminal(at: .beside(session, axis)) } else { openTerminal(session.alias, at: .beside(session, axis)) }
    }

    func keeper(of alias: String) -> SessionKeeper? {
        access(keyPath: \.keepers)
        return keepers[alias].flatMap { SessionKeeper($0) }
    }

    func setKeeper(_ keeper: SessionKeeper?, of alias: String) { keepers[alias] = keeper?.text }

    private var keepers: [String: String] {
        get {
            access(keyPath: \.keepers)
            return defaults.dictionary(forKey: SettingKey.sessionKeepers) as? [String: String] ?? [:]
        }
        set { withMutation(keyPath: \.keepers) { defaults.set(newValue, forKey: SettingKey.sessionKeepers) } }
    }

    func copyCommand(_ host: HostEntry) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("ssh \(host.alias)", forType: .string)
    }

    // MARK: Testing

    func test(_ host: HostEntry) {
        finishEditing()
        guard loaded?.config.aliases.contains(host.alias) == true else {
            notice = Notice(title: "Can’t Test “\(host.alias)” Yet", message: "ssh only knows saved hosts. Review and save your changes first.")
            return
        }
        let alias = host.alias
        var ssh = "/usr/bin/ssh"
        #if DEBUG
        if let other = ProcessInfo.processInfo.environment["KITBAG_SSH"] { ssh = other }
        #endif
        var test = ConnectionTest(configPath: isUserConfig ? nil : configPath, ssh: ssh)
        let isGuarded = guardedKey(of: host) != nil, configPath = isUserConfig ? nil : configPath, home = home
        testTasks[alias]?.cancel()
        tests[alias] = TestRun()
        testTasks[alias] = Task { [weak self] in
            var agent: PrivateAgent?
            if isGuarded, let vault = self?.vault {
                guard await UserCheck.isPresent("use this host’s key for a test") else {
                    self?.tests[alias] = nil
                    return
                }
                let paths = (try? await RemoteTarget.find(alias, configPath: configPath, home: home).keyFiles) ?? []
                agent = try? await PrivateAgent(with: vault.keys(at: paths), lifetime: .seconds(300))
                if let agent { test.environment["SSH_AUTH_SOCK"] = agent.socket }
            }
            await test.run(alias) { hops in
                await MainActor.run { if !Task.isCancelled { self?.tests[alias]?.hops = hops } }
            }
            await agent?.stop()
            if !Task.isCancelled { self?.tests[alias]?.isRunning = false }
        }
    }

    func stopTest(_ host: HostEntry) {
        testTasks[host.alias]?.cancel()
        tests[host.alias] = nil
    }

    /// Opens the browser, then tests the host again.
    func signIn(to hostname: String, then host: HostEntry) {
        guard !isSigningIn, let access = CloudflareAccess(program: cloudflared(for: host)) else { return }
        isSigningIn = true
        Task {
            let isDone = (try? await access.signIn(to: hostname)) == true
            isSigningIn = false
            if isDone { test(host) } else { notice = Notice(title: "Not Signed In", message: "Cloudflare didn’t confirm a sign-in to \(hostname).") }
        }
    }

    /// The program a host's own route names, or the installed one.
    private func cloudflared(for host: HostEntry) -> String {
        let command = inventory?.config.resolve(host.alias)["proxycommand"]?.value.split(separator: " ").first.map(String.init)
        return command.flatMap { $0.hasSuffix("/cloudflared") ? $0 : nil } ?? Self.cloudflaredPath
    }

    // MARK: Known hosts and keys

    func refresh() { refreshCount += 1 }

    /// The name ssh looks up for a host, and the files it looks in.
    func hostKeyPlace(of host: HostEntry) -> (name: String, files: [String]) {
        guard let resolution = inventory?.config.resolve(host.alias) else { return (host.alias, []) }
        let address = (resolution["hostname"]?.value ?? host.alias).replacingOccurrences(of: "%h", with: host.alias)
        let files = resolution["userknownhostsfile"]?.value.split(separator: " ").map(String.init) ?? ["~/.ssh/known_hosts", "~/.ssh/known_hosts2"]
        return (KnownHostsFile.lookupName(alias: resolution["hostkeyalias"]?.value, address: address, port: resolution["port"]?.value),
                files.map { $0.hasPrefix("~/") ? home + $0.dropFirst() : $0 }.filter { $0.hasPrefix("/") })
    }

    func forget(_ entries: [KnownHostsFile.Entry], in file: KnownHostsFile) {
        guard !isManaged(file.path) else { return }
        do {
            // Apart from the config's backups, which are restored as a set.
            try file.remove(entries, backupFolder: backupFolder.deletingLastPathComponent().appending(path: "Known Hosts Backups"))
        } catch {
            notice = Notice(title: "Can’t Forget This Server", message: explain(error))
        }
        refresh()
    }

    // MARK: Vault

    func addToVault(_ paths: [String], passphrase: String? = nil) {
        guard vault.phase == .unlocked else { page = .vault; return }
        Task {
            for path in paths where !(await vault.add(file: path, passphrase: passphrase)) {
                // The rest can be added after this one.
                lockedKeyFile = path
                break
            }
            refresh()
        }
    }

    private func full(_ path: String) -> String { path.hasPrefix("~/") ? home + path.dropFirst() : path }

    func hosts(usingVaultKey name: String) -> [HostEntry] {
        let path = full(VaultModel.path(ofPublicKey: name))
        return inventory?.hosts.filter { $0.keyFiles.contains { full($0) == path } } ?? []
    }

    /// Whether a host names a key that is only in the vault and that ssh can't get now.
    func needsVault(_ host: HostEntry) -> Bool {
        let names = host.keyFiles.map(full).filter { $0.hasPrefix(vault.publicFolder.path + "/") }
        guard !names.isEmpty else { return false }
        return names.allSatisfy { path in
            (try? String(contentsOfFile: path, encoding: .utf8)).flatMap(VaultItem.fingerprint(ofPublicKey:)).map { !vault.available.contains($0) } ?? true
        }
    }

    /// Makes the hosts that name a key file use the vault's key instead. An unsaved edit like any other.
    func useVaultKey(_ item: VaultItem, insteadOf path: String) {
        edit("Use Vault Key") { draft in
            for host in inventory?.hosts ?? [] where !host.isDisabled && !draft.isManaged(host.file) {
                for option in draft.ownOptions(of: host) where option.key == "identityfile" && full(option.text) == path {
                    try draft.setOption(option.keyword, index: option.index, to: VaultModel.path(ofPublicKey: item.name), of: host)
                }
            }
        }
    }

    /// Whether any line on disk or in the unsaved edits still names a key file.
    func isKeyFileNamed(_ path: String) -> Bool {
        guard let draft else { return true }
        return draft.base.paths.contains { file in
            [draft.base.document(at: file), draft.document(at: file)].compactMap { $0 }.contains { document in
                document.lines.contains { $0.text.contains((path as NSString).lastPathComponent) && !$0.text.contains(".ssh/vault/") }
            }
        }
    }

    func copyPublicKey(_ key: SSHKey) {
        Task {
            guard let text = await KeyList.publicKey(of: key.path) else {
                notice = Notice(title: "Can’t Copy the Public Key", message: "The key has a passphrase and there is no .pub file next to it. Make one in the terminal with ssh-keygen -y.")
                return
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    // MARK: Asking ssh

    /// `Match exec` commands `ssh -G` would run that haven't been allowed.
    var unapprovedCommands: [String] {
        access(keyPath: \.unapprovedCommands)
        return (inventory?.config.matchCommands ?? []).subtracting(defaults.stringArray(forKey: SettingKey.approvedCommands) ?? []).sorted()
    }

    func approve(_ commands: [String]) {
        withMutation(keyPath: \.unapprovedCommands) {
            defaults.set(Set((defaults.stringArray(forKey: SettingKey.approvedCommands) ?? []) + commands).sorted(), forKey: SettingKey.approvedCommands)
        }
    }

    var approvedCommands: [String] {
        access(keyPath: \.unapprovedCommands)
        return (defaults.stringArray(forKey: SettingKey.approvedCommands) ?? []).sorted()
    }

    func disapprove(_ command: String) {
        withMutation(keyPath: \.unapprovedCommands) { defaults.set(approvedCommands.filter { $0 != command }, forKey: SettingKey.approvedCommands) }
    }

    /// Where ssh would go for an agent's command. Reads the files again, as ssh will.
    private func target(of alias: String) async throws -> (RemoteTarget, keys: [VaultItem]) {
        let path = configPath, home = home, approved = Set(approvedCommands)
        let config = try await Task.detached { try LoadedConfig(rootPath: path, home: home).config }.value
        guard config.aliases.contains(alias) else { throw AgentError("“\(alias)” is no longer in the user’s SSH config.") }
        // Even looking up the host would run them.
        guard config.matchCommands.isSubset(of: approved) else { throw AgentError("The user’s SSH config runs a command that they haven’t allowed yet. Ask them to open the host in Kitbag, on the All tab.") }
        do {
            let target = try await RemoteTarget.find(alias, configPath: isUserConfig ? nil : path, home: home)
            return (target, vault.keys(at: target.keyFiles))
        } catch let error as ConfigRejected { throw AgentError("ssh can’t use this host: \(error.message)") }
    }

    /// The host's key that has to be approved each time, so ssh in a terminal can't have it.
    func guardedKey(of host: HostEntry) -> VaultItem? { vault.keys(at: host.keyFiles.map(full)).first(where: \.asksFirst) }

    func effectiveSettings(of host: HostEntry) async throws -> EffectiveSettings {
        let reader = SSHSettingsReader()
        return isUserConfig ? try await reader.currentSettings(for: host.alias) : try await reader.settings(for: host.alias, configPath: "\(home)/.ssh/config")
    }

    // MARK: Doctor

    var findings: [Finding] {
        var all = localFindings + cloudflareFindings
        if isOldAppRunning {
            all.append(Finding(id: "old-app", severity: .warning, title: "SSH Config Editor is open",
                               detail: "If it saves, it may write an older copy of your config over newer changes. How it treats Include and Match lines is unknown.",
                               advice: "Quit it without saving."))
        }
        return all.enumerated().sorted { ($0.element.severity.rawValue, $0.offset) < ($1.element.severity.rawValue, $1.offset) }.map(\.element)
    }

    /// Runs when the Doctor page opens for the first time, and from Check Again.
    func checkCloudflare(again: Bool = false) async {
        guard let inventory, !isCheckingCloudflare, again || !hasCheckedCloudflare else { return }
        isCheckingCloudflare = true
        cloudflareFindings = await Task.detached { await Doctor(inventory).cloudflareFindings() }.value
        hasCheckedCloudflare = true
        isCheckingCloudflare = false
    }

    // MARK: Window

    func landPager(on id: String) {
        if spaceID != id { finishEditing(); spaceID = id }
    }

    func moveSpace(_ id: String, to index: Int) {
        guard let from = spaces.firstIndex(where: { $0.id == id }), spaces.indices.contains(index) else { return }
        spaces.insert(spaces.remove(at: from), at: index)
        defaults.set(spaces.map(\.id), forKey: SettingKey.groupOrder)
    }

    func toggleSidebar() {
        withAnimation(.snappy(duration: 0.28)) { isSidebarVisible.toggle() }
    }

    /// The light or dark mode of the space whose page leads the sidebar; `nil` follows the system.
    func spaceScheme(tint: ThemeTint) -> ColorScheme? {
        guard tint != .off else { return nil }
        let id = pager.leadingID ?? pager.currentID(model: self)
        return SpaceTheme(id.flatMap(space(withID:))).colorScheme
    }
}
