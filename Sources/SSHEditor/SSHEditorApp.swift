import AppKit
import SSHConfigKit
import SSHRuntime
import SwiftUI

@main
struct SSHEditorApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    static let model = AppModel()
    private var model: AppModel { Self.model }

    init() {
        SettingKey.registerDefaults(in: .standard)
    }

    var body: some Scene {
        Window("SSH Editor", id: "main") {
            ContentView(model: model)
                .frame(minWidth: 760, minHeight: 480)
                .modifier(Themed())
        }
        .defaultSize(width: 1280, height: 800)
        .windowStyle(.hiddenTitleBar)
        .restorationBehavior(.disabled)
        .commands { AppCommands(model: model) }
        Settings { SettingsView(model: model) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        WindowSnapshot.runIfAsked(SSHEditorApp.model)
        #endif
    }

    /// Asks before unsaved edits are lost.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let model = SSHEditorApp.model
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

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// What the menus show. The window publishes it, because menus don't notice changes in the model.
struct MenuState: Equatable {
    let spaces: [HostSpace]
    /// The host the Host menu acts on.
    let host: HostEntry?
    let isSidebarVisible: Bool
    let terminal: TerminalApp
    let hasChanges: Bool

    init(_ model: AppModel) {
        spaces = model.spaces
        host = model.page == .hosts ? model.selectedHost : nil
        isSidebarVisible = model.isSidebarVisible
        terminal = model.terminalApp
        hasChanges = model.hasChanges && model.conflicts.isEmpty
    }

    /// SwiftUI rebuilds a menu only when it opens. Until then the shortcuts of new groups don't exist
    /// and Connect stays disabled, so this asks for the rebuild an opening menu would get.
    static func refreshMenus() {
        Task {
            // After SwiftUI has passed the new state on to the commands.
            try? await Task.sleep(for: .milliseconds(50))
            for item in NSApp.mainMenu?.items ?? [] where ["File", "Host", "Go"].contains(item.title) {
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
            Button("Close") { NSApp.keyWindow?.performClose(nil) }
                .keyboardShortcut("w", modifiers: .command)
        }
        CommandMenu("Host") { HostMenu(model: model, host: state?.host, terminal: state?.terminal ?? .terminal) }
        CommandGroup(replacing: .sidebar) {
            Button(state?.isSidebarVisible != false ? "Hide Sidebar" : "Show Sidebar") { model.toggleSidebar() }
                .keyboardShortcut("s", modifiers: [.command, .control])
        }
        CommandMenu("Go") { GoMenu(model: model, spaces: state?.spaces ?? []) }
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

private struct GoMenu: View {
    let model: AppModel
    let spaces: [HostSpace]

    var body: some View {
        ForEach(Array(SidebarPage.allCases.enumerated()), id: \.element) { index, page in
            Button(page.title) { model.page = page }
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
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
