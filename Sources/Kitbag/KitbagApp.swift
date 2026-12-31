import AgentAccess
import AppKit
import SSHConfigKit
import SSHRuntime
import SwiftUI

@main
struct KitbagApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    static let model = AppModel()
    private var model: AppModel { Self.model }
    /// Watched here because a scene doesn't notice changes in the model.
    @AppStorage(SettingKey.agentAccess) private var hasAgentAccess = false
    @AppStorage(SettingKey.browserAccess) private var hasBrowserAccess = false
    @AppStorage(SettingKey.calculatorShortcut) private var calculatorShortcut = ""
    @AppStorage(SettingKey.terminalShortcut) private var terminalShortcut = ""
    @AppStorage(SettingKey.expandsInOtherApps) private var expandsInOtherApps = false
    @AppStorage(SettingKey.hasTunnels) private var hasTunnels = false

    private var needsMenuBar: Bool { hasAgentAccess || hasBrowserAccess || !calculatorShortcut.isEmpty || !terminalShortcut.isEmpty || expandsInOtherApps || hasTunnels }

    init() {
        SettingKey.registerDefaults(in: .standard)
    }

    var body: some Scene {
        Window("Kitbag", id: "main") {
            ContentView(model: model)
                .frame(minWidth: 760, minHeight: 480)
                .modifier(Themed())
        }
        .defaultSize(width: 1280, height: 800)
        .windowStyle(.hiddenTitleBar)
        .restorationBehavior(.disabled)
        .commands { AppCommands(model: model) }
        Settings { SettingsView(model: model) }
        // SwiftUI also reports an icon that went because nothing needs it any more. Only the user's own removal turns things off.
        MenuBarExtra(isInserted: Binding { needsMenuBar } set: { if !$0, needsMenuBar { model.tunnels.closeAll(); (model.agents.isOn, model.browser.isOn, model.quickCalculator.shortcut.hotKey, model.quickTerminal.shortcut.hotKey, model.expander.worksInOtherApps) = (false, false, nil, nil, false) } }) {
            MenuBarMenu(model: model)
        } label: { MenuBarIcon(vault: model.vault) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        guard let problem = KitbagApp.model.moveProblem else { return }
        let alert = NSAlert()
        alert.messageText = "Kitbag can’t copy the data of SSH Editor"
        alert.informativeText = problem
        alert.addButton(withTitle: "Quit")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
        exit(1)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Reminders.prepare()
        KitbagApp.model.explainMove()
        KitbagApp.model.agents.start()
        KitbagApp.model.browser.start()
        KitbagApp.model.quickCalculator.shortcut.start()
        KitbagApp.model.quickTerminal.shortcut.start()
        KitbagApp.model.expander.start()
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Self.leaveDockIfClosed() }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { KitbagApp.model.terminals.noticeSeen() }
        }
        #if DEBUG
        WindowSnapshot.runIfAsked(KitbagApp.model)
        #endif
    }

    /// With its window closed the app is only in the menu bar.
    private static func leaveDockIfClosed() {
        Task {
            try? await Task.sleep(for: .milliseconds(100))
            guard KitbagApp.model.staysInMenuBar, !NSApp.windows.contains(where: { ($0.isVisible || $0.isMiniaturized) && $0.canBecomeMain }) else { return }
            NSApp.setActivationPolicy(.accessory)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        KitbagApp.model.files.quit()
        KitbagApp.model.tunnels.quit()
        KitbagApp.model.servers.quit()
        KitbagApp.model.agents.stop()
        KitbagApp.model.browser.stop()
    }

    /// Asks before unsaved edits are lost.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let model = KitbagApp.model
        model.finishEditing()
        if let draft = model.vault.draft, draft.isChanged {
            let alert = NSAlert()
            alert.messageText = "“\(draft.path)” has unsaved changes"
            alert.informativeText = "The vault still has the old version of this secret."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Discard").hasDestructiveAction = true
            guard alert.runModal() == .alertSecondButtonReturn else {
                model.openWindow()
                model.page = .secrets
                return .terminateCancel
            }
            model.vault.draft = nil
        }
        if let draft = model.vault.loginDraft, draft.isChanged {
            let alert = NSAlert()
            alert.messageText = "“\(draft.title.isEmpty ? "New Login" : draft.title)” has unsaved changes"
            alert.informativeText = "They haven’t been saved to the vault."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Discard").hasDestructiveAction = true
            guard alert.runModal() == .alertSecondButtonReturn else {
                model.openWindow()
                model.page = .logins
                return .terminateCancel
            }
            model.vault.loginDraft = nil
        }
        if ShellRunner.runningCount > 0 {
            let alert = NSAlert()
            alert.messageText = "A command for an agent is still running"
            alert.informativeText = "Quitting stops it right away."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Quit").hasDestructiveAction = true
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        }
        let busy = model.terminals.busySessions
        if !busy.isEmpty {
            let alert = NSAlert()
            alert.messageText = busy.count == 1 ? "A terminal is still in use" : "\(busy.count) terminals are still in use"
            alert.informativeText = "Quitting closes \(Set(busy.map { $0.isLocal ? $0.screen.runningProgram ?? $0.alias : $0.alias }).sorted().prefix(5).joined(separator: ", ")). Programs you started there may stop, unless tmux or screen keeps them."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Quit").hasDestructiveAction = true
            guard alert.runModal() == .alertSecondButtonReturn else {
                model.openWindow()
                return .terminateCancel
            }
        }
        if model.files.hasWork {
            let alert = NSAlert()
            alert.messageText = "Files are still being copied, changed or edited"
            alert.informativeText = model.files.quitWarning
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Quit").hasDestructiveAction = true
            guard alert.runModal() == .alertSecondButtonReturn else {
                model.openWindow()
                model.page = .files
                return .terminateCancel
            }
        }
        if !model.snippets.flush() {
            let alert = NSAlert()
            alert.messageText = "A snippet couldn’t be saved"
            alert.informativeText = model.snippets.open?.problem ?? ""
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Quit Anyway").hasDestructiveAction = true
            guard alert.runModal() == .alertSecondButtonReturn else {
                model.openWindow()
                model.page = .snippets
                return .terminateCancel
            }
        }
        if !model.calculator.flush() {
            let alert = NSAlert()
            alert.messageText = "A sheet couldn’t be saved"
            alert.informativeText = model.calculator.open.problem ?? ""
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Quit Anyway").hasDestructiveAction = true
            guard alert.runModal() == .alertSecondButtonReturn else {
                model.openWindow()
                model.page = .calculator
                return .terminateCancel
            }
        }
        guard model.hasChanges else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "You have unsaved changes"
        alert.informativeText = "Your SSH config still has the old version."
        alert.addButton(withTitle: "Review Changes")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Discard and Quit").hasDestructiveAction = true
        let answer = alert.runModal()
        if answer == .alertThirdButtonReturn { return .terminateNow }
        // Closing the window quits too, so it may be gone.
        model.openWindow()
        if answer == .alertFirstButtonReturn { model.review() }
        return .terminateCancel
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !KitbagApp.model.staysInMenuBar }
}

/// What the menus show. The window publishes it, because menus don't notice changes in the model.
struct MenuState: Equatable {
    let spaces: [HostSpace]
    /// The host the Host menu acts on.
    let host: HostEntry?
    let isSidebarVisible: Bool
    let terminal: TerminalApp
    let hasChanges: Bool
    /// The Terminal page shows a session.
    let hasSession: Bool
    /// Its tab has more than one.
    let hasPanes: Bool
    /// The Files page is shown.
    let hasFiles: Bool

    init(_ model: AppModel) {
        spaces = model.spaces
        host = model.page == .hosts ? model.selectedHost : nil
        isSidebarVisible = model.isSidebarVisible
        terminal = model.terminalApp
        hasChanges = model.hasChanges && model.conflicts.isEmpty
        hasSession = model.page == .terminal && model.terminals.main.selected != nil
        hasPanes = hasSession && (model.terminals.main.selectedTab?.panes.ids.count ?? 0) > 1
        hasFiles = model.page == .files
    }

    /// SwiftUI rebuilds a menu only when it opens. Until then the shortcuts of new groups don't exist
    /// and Connect stays disabled, so this asks for the rebuild an opening menu would get.
    static func refreshMenus() {
        Task {
            // After SwiftUI has passed the new state on to the commands.
            try? await Task.sleep(for: .milliseconds(50))
            for item in NSApp.mainMenu?.items ?? [] where ["File", "Host", "Terminal", "Go"].contains(item.title) {
                if let menu = item.submenu { menu.delegate?.menuNeedsUpdate?(menu) }
            }
        }
    }
}

extension FocusedValues {
    @Entry var menuState: MenuState?
}

private struct AppCommands: Commands {
    let model: AppModel
    @FocusedValue(\.menuState) private var state

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Host…") { model.finishEditing(); model.page = .hosts; model.sheet = .newHost }
                .keyboardShortcut("n", modifiers: .command)
            Button("New Host From Google Cloud…") { model.finishEditing(); model.page = .hosts; model.sheet = .googleCloud }
            Button("Add Hosts From Tailscale…") { model.finishEditing(); model.page = .hosts; model.sheet = .tailscale }
            Button("New Group…") { model.promptForGroup(in: nil) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .saveItem) {
            // Always enabled: a value still being typed only becomes a change when this ends the typing.
            Button("Review and Save…") { model.review() }
                .keyboardShortcut("s", modifiers: .command)
            Button("Discard Changes") { Task { await model.discardChanges() } }
                .disabled(state?.hasChanges != true)
            Divider()
            Button("Restore a Backup…") { model.finishEditing(); model.sheet = .backups }
            Divider()
            Button("Close") {
                // Like a browser: the tab first, or the pane.
                if state?.hasSession == true, let session = model.terminals.main.selected { model.terminals.close(session) } else { NSApp.keyWindow?.performClose(nil) }
            }
                .keyboardShortcut("w", modifiers: .command)
        }
        CommandMenu("Host") { HostMenu(model: model, host: state?.host, terminal: state?.terminal ?? .terminal) }
        CommandMenu("Terminal") { TerminalMenu(model: model, hasSession: state?.hasSession == true, hasPanes: state?.hasPanes == true) }
        CommandGroup(replacing: .sidebar) {
            Button(state?.isSidebarVisible != false ? "Hide Sidebar" : "Show Sidebar") { model.toggleSidebar() }
                .keyboardShortcut("s", modifiers: [.command, .control])
        }
        CommandMenu("Go") { GoMenu(model: model, spaces: state?.spaces ?? [], hasFiles: state?.hasFiles == true) }
    }
}

private struct HostMenu: View {
    let model: AppModel
    let host: HostEntry?
    let terminal: TerminalApp

    var body: some View {
        Button("Search…") {
            model.searchQuery = ""
            model.isSearching.toggle()
        }
        .keyboardShortcut("k", modifiers: .command)
        Divider()
        Group {
            Button("Connect") { if let host { model.connect(host) } }
                .keyboardShortcut("o", modifiers: .command)
            Button("Copy SSH Command") { if let host { model.copyCommand(host) } }
                .keyboardShortcut("c", modifiers: [.command, .shift])
        }
        .disabled(host == nil)
        if let host {
            Divider()
            HostActions(model: model, host: host)
            Divider()
        }
        Picker("Connect In", selection: Binding { terminal } set: { model.terminalApp = $0 }) {
            ForEach(TerminalApp.allCases.filter(AppModel.isInstalled)) { Text($0.title).tag($0) }
        }
    }
}

private struct TerminalMenu: View {
    let model: AppModel
    let hasSession: Bool
    let hasPanes: Bool

    /// Only while they do something: other pages use some of the same keys.
    private func keys(_ key: KeyEquivalent, _ modifiers: EventModifiers, _ isUsed: Bool) -> KeyboardShortcut? { isUsed ? KeyboardShortcut(key, modifiers: modifiers) : nil }

    var body: some View {
        let terminals = model.terminals, group = terminals.main
        Button(hasSession ? "New Tab Like This One" : "New Tab") { model.openSameTerminal() }.keyboardShortcut("t", modifiers: .command)
        Button("New Tab on This Mac") { model.openLocalTerminal() }.keyboardShortcut("t", modifiers: [.command, .option])
        Button("Terminal Window Over Any App") { model.quickTerminal.show() }
        Divider()
        Group {
            Button("Split Right") { model.splitTerminal(.across, in: group) }.keyboardShortcut(keys("d", .command, hasSession))
            Button("Split Down") { model.splitTerminal(.down, in: group) }.keyboardShortcut(keys("d", [.command, .shift], hasSession))
        }
        .disabled(!hasSession)
        Group {
            Button("Next Pane") { group.selectAdjacentPane(1) }.keyboardShortcut(keys("]", .command, hasPanes))
            Button("Previous Pane") { group.selectAdjacentPane(-1) }.keyboardShortcut(keys("[", .command, hasPanes))
            Menu("Go to Pane") {
                Button("Left") { group.selectPane(.left) }.keyboardShortcut(keys(.leftArrow, [.command, .control], hasPanes))
                Button("Right") { group.selectPane(.right) }.keyboardShortcut(keys(.rightArrow, [.command, .control], hasPanes))
                Button("Above") { group.selectPane(.up) }.keyboardShortcut(keys(.upArrow, [.command, .control], hasPanes))
                Button("Below") { group.selectPane(.down) }.keyboardShortcut(keys(.downArrow, [.command, .control], hasPanes))
            }
        }
        .disabled(!hasPanes)
        Divider()
        Group {
            Button("Find…") { group.selected?.screen.find(.showFindInterface) }.keyboardShortcut("f", modifiers: .command)
            Button("Find Next") { group.selected?.screen.find(.nextMatch) }.keyboardShortcut("g", modifiers: .command)
            Button("Find Previous") { group.selected?.screen.find(.previousMatch) }.keyboardShortcut("g", modifiers: [.command, .shift])
            Divider()
            Button("Insert Snippet…") { if group.selected?.phase == .running { group.isPickingSnippet = true } }.keyboardShortcut("k", modifiers: [.command, .shift])
            Button("Disconnect or Stop Program…") { if let session = group.selected { terminals.disconnect(session) } }.keyboardShortcut(keys(".", [.command, .control], hasSession))
            Divider()
            Button("Bigger Text") { terminals.changeSize(by: 1) }.keyboardShortcut("+", modifiers: .command)
            Button("Smaller Text") { terminals.changeSize(by: -1) }.keyboardShortcut("-", modifiers: .command)
            Divider()
            Button("Next Tab") { group.selectAdjacentTab(1) }.keyboardShortcut("]", modifiers: [.command, .shift])
            Button("Previous Tab") { group.selectAdjacentTab(-1) }.keyboardShortcut("[", modifiers: [.command, .shift])
        }
        .disabled(!hasSession)
    }
}

private struct GoMenu: View {
    let model: AppModel
    let spaces: [HostSpace]
    let hasFiles: Bool

    private static func shortcut(_ page: SidebarPage) -> KeyboardShortcut {
        switch page {
        case .files: KeyboardShortcut("f", modifiers: [.command, .option])
        case .connections: KeyboardShortcut("k", modifiers: [.command, .option])
        case .snippets: KeyboardShortcut("s", modifiers: [.command, .option])
        case .calculator: KeyboardShortcut("c", modifiers: [.command, .option])
        case .disk: KeyboardShortcut("u", modifiers: [.command, .option])
        // The tenth is ⌘0. There are no digits after that.
        default: KeyboardShortcut(KeyEquivalent(Character("\((SidebarPage.allCases.firstIndex(of: page)! + 1) % 10)")), modifiers: .command)
        }
    }

    var body: some View {
        if hasFiles {
            let files = model.files
            Button("Back") { files.goBack(files.active) }.keyboardShortcut("[", modifiers: .command)
            Button("Forward") { files.goForward(files.active) }.keyboardShortcut("]", modifiers: .command)
            Button("Enclosing Folder") { files.goUp(files.active) }.keyboardShortcut(.upArrow, modifiers: .command)
            Divider()
        }
        ForEach(PageGroup.allCases) { group in
            Section(group.rawValue) {
                ForEach(group.pages) { page in Button(page.title) { model.page = page }.keyboardShortcut(Self.shortcut(page)) }
            }
        }
        Divider()
        ForEach(Array(spaces.prefix(9).enumerated()), id: \.element.id) { index, space in
            Button(space.name) {
                model.page = .hosts
                model.pager.show(space.id, model: model)
            }
            .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.command, .option])
        }
        Divider()
        Button("Previous Group") { model.pager.showAdjacent(-1, model: model) }
            .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
        Button("Next Group") { model.pager.showAdjacent(1, model: model) }
            .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
    }
}
