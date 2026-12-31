import AgentAccess
import AppKit
import Panes
import SSHRuntime
import SSHVault

/// One program in a terminal: a connection, or a shell of this Mac.
@Observable
final class TerminalSession: Identifiable {
    enum Phase: Equatable {
        case running
        case ended(Int32?)
    }

    /// A snippet to put in once the server is ready, which only the user can see.
    struct Waiting {
        let title: String
        let code: String
        let runs: Bool
    }

    /// Something other than a shell, such as the logs of a container.
    struct RemoteTask {
        let title: String
        let command: String
    }

    let id = UUID()
    /// The host's name, or “This Mac”.
    let alias: String
    let isLocal: Bool
    /// The folder of a local shell and what runs in it.
    fileprivate(set) var place = ""
    /// What a local shell runs right now, as of the last look.
    fileprivate(set) var program: String?
    @ObservationIgnored fileprivate var start = ContinuousClock.now
    var waiting: Waiting?
    fileprivate(set) var keeper: SessionKeeper?
    fileprivate(set) var task: RemoteTask?
    /// What the server calls it. Not to be trusted, so it is only shown next to the host's own name.
    fileprivate(set) var title = ""
    fileprivate(set) var phase = Phase.running
    fileprivate(set) var screen = TerminalScreen()
    @ObservationIgnored fileprivate var agent: PrivateAgent?
    /// A program in it sent a notification that the user hasn't seen yet.
    fileprivate(set) var hasNotice = false
    @ObservationIgnored fileprivate var limit = NoticeLimit()

    /// It is in the window that takes the keys, so nothing has to point there.
    var isInSight: Bool { screen.view.window?.isKeyWindow == true }

    fileprivate init(alias: String, isLocal: Bool) { (self.alias, self.isLocal) = (alias, isLocal) }

    /// Whether something can end while the terminal stays: a connection, or the program a shell of this Mac runs.
    var canDisconnect: Bool { phase == .running && (!isLocal || program != nil) }

    /// Different after reconnecting.
    var screenID: ObjectIdentifier { ObjectIdentifier(screen) }
}

typealias PaneAxis = PaneTree<UUID>.Axis

/// Where a new terminal goes.
enum TerminalPlace {
    case newTab(isQuick: Bool = false)
    /// Next to another one, in the same tab.
    case beside(TerminalSession, PaneAxis)
    /// Where it was, after it ended.
    case again(TerminalSession)

    var session: TerminalSession? { switch self { case .newTab: nil; case .beside(let session, _), .again(let session): session } }
}

/// One tab, with one or more terminals in it.
@Observable
final class TerminalTab: Identifiable {
    let id = UUID()
    var panes: PaneTree<UUID>
    /// The terminal that takes what is typed.
    var focusedID: UUID

    fileprivate init(_ session: TerminalSession) { (panes, focusedID) = (PaneTree(session.id), session.id) }
}

/// The tabs of one window.
@Observable
final class TerminalGroup {
    /// Whether it belongs to the window over every app.
    let isQuick: Bool
    fileprivate(set) var tabs: [TerminalTab] = []
    fileprivate(set) var sessions: [TerminalSession] = []
    var selectedTabID: UUID?
    var isPickingSnippet = false

    fileprivate init(isQuick: Bool) { self.isQuick = isQuick }

    var selectedTab: TerminalTab? { tabs.first { $0.id == selectedTabID } }
    var selected: TerminalSession? { selectedTab.flatMap { session($0.focusedID) } }

    func session(_ id: UUID) -> TerminalSession? { sessions.first { $0.id == id } }
    func tab(of session: TerminalSession) -> TerminalTab? { tabs.first { $0.panes.ids.contains(session.id) } }
    func sessions(in tab: TerminalTab) -> [TerminalSession] { tab.panes.ids.compactMap(session) }

    /// Shows it and types there.
    func select(_ session: TerminalSession) {
        guard let tab = tab(of: session) else { return }
        if tab.focusedID != session.id { tab.focusedID = session.id }
        if selectedTabID != tab.id { selectedTabID = tab.id }
        // A tab that wasn't shown takes the focus itself once it is.
        session.screen.focus()
    }

    func selectAdjacentTab(_ step: Int) {
        guard let index = tabs.firstIndex(where: { $0.id == selectedTabID }) else { return }
        selectedTabID = tabs[(index + step + tabs.count) % tabs.count].id
    }

    func selectAdjacentPane(_ step: Int) {
        guard let tab = selectedTab, let next = tab.panes.next(after: tab.focusedID, by: step).flatMap(session) else { return }
        select(next)
    }

    func selectPane(_ direction: PaneTree<UUID>.Direction) {
        guard let tab = selectedTab, let next = tab.panes.neighbor(of: tab.focusedID, direction).flatMap(session) else { return }
        select(next)
    }

    fileprivate func add(_ session: TerminalSession, at place: TerminalPlace) {
        sessions.append(session)
        // The other one may be gone by the time a connection is allowed.
        if case .beside(let other, let axis) = place, let tab = tab(of: other), tab.panes.split(other.id, axis, with: session.id) {
            (tab.focusedID, selectedTabID) = (session.id, tab.id)
        } else {
            let tab = TerminalTab(session)
            tabs.append(tab)
            selectedTabID = tab.id
        }
    }

    fileprivate func remove(_ session: TerminalSession) {
        guard let tab = tab(of: session), let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        if let next = tab.panes.remove(session.id) {
            if tab.focusedID == session.id {
                tab.focusedID = next
                if selectedTabID == tab.id { self.session(next)?.screen.focus() }
            }
        } else {
            tabs.remove(at: index)
            if selectedTabID == tab.id { selectedTabID = tabs.isEmpty ? nil : tabs[min(index, tabs.count - 1)].id }
        }
        sessions.removeAll { $0.id == session.id }
    }
}

/// The open connections. They stay when another page is shown, and when the window is closed while the app runs on.
@Observable
final class TerminalsModel {
    let main = TerminalGroup(isQuick: false)
    let quick = TerminalGroup(isQuick: true)
    /// Called when the window over every app has nothing left to show.
    @ObservationIgnored var onQuickEmpty: () -> Void = {}
    /// Where questions about the terminals of that window belong.
    @ObservationIgnored var quickWindow: () -> NSWindow? = { nil }

    var sessions: [TerminalSession] { main.sessions + quick.sessions }
    /// Those that closing would interrupt. A shell of this Mac that waits at its prompt isn't one.
    var busySessions: [TerminalSession] { sessions.filter(isBusy) }
    private func isBusy(_ session: TerminalSession) -> Bool { session.phase == .running && (!session.isLocal || session.screen.runningProgram != nil) }

    func group(of session: TerminalSession) -> TerminalGroup? { [main, quick].first { $0.session(session.id) != nil } }
    func group(for place: TerminalPlace) -> TerminalGroup {
        if case .newTab(let isQuick) = place { return isQuick ? quick : main }
        return place.session.flatMap(group) ?? main
    }

    /// A shell on this Mac.
    func openLocal(folder: String, home: String, at place: TerminalPlace, waiting: TerminalSession.Waiting? = nil) {
        let session = prepare("This Mac", isLocal: true, at: place, waiting: waiting)
        // It may have been deleted meanwhile.
        let folder = FileManager.default.fileExists(atPath: folder) ? folder : home
        session.screen.start([LocalShell.path], name: LocalShell.name, environment: Self.withTerminal(LocalShell.environment(home: home)), folder: folder)
        updatePlaces(in: group(of: session) ?? main)
    }

    /// The system doesn't say when a shell changes its folder, so the page asks now and then.
    func updatePlaces(in group: TerminalGroup) {
        for session in group.sessions where session.isLocal && session.phase == .running {
            let folder = session.screen.folder.map { $0 == NSHomeDirectory() ? "~" : ($0 as NSString).lastPathComponent }
            let program = session.screen.runningProgram, new = [program, folder].compactMap(\.self).joined(separator: " in ")
            if new != session.place { session.place = new }
            if program != session.program { session.program = program }
        }
    }

    private static func withTerminal(_ environment: [String: String]) -> [String: String] {
        environment.merging(["TERM": "xterm-256color", "COLORTERM": "truecolor"]) { $1 }
    }

    func open(_ alias: String, _ arguments: [String], keeper: SessionKeeper?, task: TerminalSession.RemoteTask? = nil, agent: PrivateAgent?, home: String, at place: TerminalPlace, waiting: TerminalSession.Waiting? = nil) {
        let session = prepare(alias, isLocal: false, at: place, waiting: waiting)
        session.keeper = keeper
        session.task = task
        session.agent = agent
        var environment = Self.withTerminal(ShellRunner.baseEnvironment(home: home))
        environment["LANG"] = ProcessInfo.processInfo.environment["LANG"] ?? environment["LANG"]
        session.screen.start(arguments, environment: environment, folder: home)
    }

    private func prepare(_ alias: String, isLocal: Bool, at place: TerminalPlace, waiting: TerminalSession.Waiting?) -> TerminalSession {
        let group = group(for: place), session: TerminalSession
        if case .again(let old) = place, group.session(old.id) != nil {
            session = old
            session.screen = TerminalScreen()
            session.phase = .running
            session.title = ""
            group.select(session)
        } else {
            session = TerminalSession(alias: alias, isLocal: isLocal)
            group.add(session, at: place)
        }
        session.start = .now
        if let waiting { session.waiting = waiting }
        let screen = session.screen
        screen.onTitle = { [weak session] title in session?.title = String(title.filter { !$0.isNewline }.prefix(60)) }
        screen.onNotice = { [weak self, weak session] in if let session { self?.notify(session, title: $0, text: $1) } }
        screen.onEnd = { [weak self, weak session, weak screen] code in
            guard let self, let session, session.screen === screen else { return }
            session.phase = .ended(code)
            session.program = nil
            dropAgent(of: session)
            // Left with `exit`. Anything else stays to be read. A shell of this Mac ends with the code of its
            // last command, which says nothing, unless it couldn't even start.
            if code == 0 || (session.isLocal && code != nil && session.start.duration(to: .now) > .seconds(2)) { remove(session) }
        }
        return session
    }

    // MARK: Notifications

    /// Shows what a program wants to tell, unless the user is looking at it already.
    private func notify(_ session: TerminalSession, title: String, text: String) {
        guard UserDefaults.standard.bool(forKey: session.isLocal ? SettingKey.terminalNotifies : SettingKey.terminalServersNotify),
              !session.isInSight, group(of: session) != nil, let notice = TerminalNotice(title: title, text: text) else { return }
        session.hasNotice = true
        // The dot stays either way.
        guard session.limit.allows() else { return }
        // The host's own name comes first, because the rest is up to the program.
        Reminders.show(title: session.alias, subtitle: notice.title, text: notice.text, terminal: session.id)
    }

    /// Takes away the dots and notifications of terminals that the user sees now.
    func noticeSeen() {
        for session in sessions where session.hasNotice && session.isInSight { forgetNotice(of: session) }
    }

    private func forgetNotice(of session: TerminalSession) {
        session.hasNotice = false
        Reminders.remove(terminal: session.id)
    }

    func close(_ session: TerminalSession) { close([session], isTab: group(of: session)?.tab(of: session)?.panes.ids.count == 1) }
    func close(_ tab: TerminalTab, in group: TerminalGroup) { close(group.sessions(in: tab), isTab: true) }

    /// Asks first if something is still going on there.
    private func close(_ closing: [TerminalSession], isTab: Bool) {
        let busy = closing.filter(isBusy)
        guard let first = busy.first else { return end(closing) }
        let alert = NSAlert()
        if busy.count > 1 {
            alert.messageText = "Close \(busy.count) terminals that are still in use?"
            alert.informativeText = "This ends \(Set(busy.map { $0.isLocal ? $0.screen.runningProgram ?? $0.alias : $0.alias }).sorted().joined(separator: ", ")). Programs you started there may stop, unless tmux or screen keeps them."
        } else {
            alert.messageText = first.isLocal ? "Close this \(isTab ? "tab" : "pane")?" : "Close the connection to “\(first.alias)”?"
            alert.informativeText = first.isLocal ? "“\(first.screen.runningProgram ?? "A program")” is still running in it and will stop." : first.keeper.map { "\($0.program.rawValue) keeps your programs running on the server." } ?? "Programs you started there may stop."
        }
        ask(alert, "Close", about: first) { [weak self] in self?.end(closing) }
    }

    /// Ends the connection, or the program a shell of this Mac runs, and keeps the terminal with what it shows.
    /// For a connection that no longer answers, which ssh may wait for without end.
    func disconnect(_ session: TerminalSession) {
        guard isBusy(session) else { return }
        let alert = NSAlert(), program = session.screen.runningProgram ?? "A program"
        alert.messageText = session.isLocal ? "Stop “\(program)”?" : "Disconnect from “\(session.alias)”?"
        alert.informativeText = session.isLocal ? "It ends as if you had closed its terminal, also when it no longer reacts. The terminal stays open."
            : (session.keeper.map { "\($0.program.rawValue) keeps your programs running on the server." } ?? "Programs you started there may stop.") + " The terminal stays, and you can reconnect in it."
        ask(alert, session.isLocal ? "Stop" : "Disconnect", about: session) { [weak self] in
            // It may have ended by itself meanwhile, and then a shell would be in front.
            guard let self, isBusy(session) else { return }
            session.screen.endProgram()
        }
    }

    private func ask(_ alert: NSAlert, _ action: String, about session: TerminalSession, then act: @escaping () -> Void) {
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: "Cancel")
        // Kitbag may not be the front app there, and a question of its own could end up behind that one.
        if group(of: session)?.isQuick == true, let window = quickWindow() {
            alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { act() } }
        } else if alert.runModal() == .alertFirstButtonReturn { act() }
    }

    private func end(_ closing: [TerminalSession]) {
        for session in closing where group(of: session) != nil {
            session.screen.stop()
            dropAgent(of: session)
            if session.hasNotice { forgetNotice(of: session) }
            remove(session)
        }
    }

    private func remove(_ session: TerminalSession) {
        guard let group = group(of: session) else { return }
        group.remove(session)
        if group.isQuick, group.tabs.isEmpty { onQuickEmpty() }
    }

    private func dropAgent(of session: TerminalSession) {
        guard let agent = session.agent else { return }
        session.agent = nil
        Task { await agent.stop() }
    }

    func applySettings() { sessions.forEach { $0.screen.applySettings() } }

    func changeSize(by step: Double) {
        UserDefaults.standard.set((TerminalSettings.size + step).clamped(to: TerminalSettings.sizes), forKey: SettingKey.terminalFontSize)
        applySettings()
    }
}
