import AgentAccess
import AppKit
import SSHRuntime
import SSHVault

/// One tab of the Terminal page.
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

    let id = UUID()
    /// The host's name, or “This Mac”.
    let alias: String
    let isLocal: Bool
    /// The folder of a local shell and what runs in it.
    fileprivate(set) var place = ""
    @ObservationIgnored fileprivate var start = ContinuousClock.now
    var waiting: Waiting?
    fileprivate(set) var keeper: SessionKeeper?
    /// What the server calls it. Not to be trusted, so it is only shown next to the host's own name.
    fileprivate(set) var title = ""
    fileprivate(set) var phase = Phase.running
    fileprivate(set) var screen = TerminalScreen()
    @ObservationIgnored fileprivate var agent: PrivateAgent?

    fileprivate init(alias: String, isLocal: Bool) { (self.alias, self.isLocal) = (alias, isLocal) }

    /// Different after reconnecting.
    var screenID: ObjectIdentifier { ObjectIdentifier(screen) }
}

/// The open connections. They stay when another page is shown, and when the window is closed while the app runs on.
@Observable
final class TerminalsModel {
    private(set) var sessions: [TerminalSession] = []
    var selectedID: UUID?
    var isPickingSnippet = false

    var selected: TerminalSession? { sessions.first { $0.id == selectedID } }
    /// Those that closing would interrupt. A shell of this Mac that waits at its prompt isn't one.
    var busySessions: [TerminalSession] { sessions.filter { $0.phase == .running && (!$0.isLocal || $0.screen.runningProgram != nil) } }

    /// A shell on this Mac, in a new tab or in that of an ended one.
    func openLocal(folder: String, home: String, in old: TerminalSession? = nil, waiting: TerminalSession.Waiting? = nil) {
        let session = prepare("This Mac", isLocal: true, in: old, waiting: waiting)
        // It may have been deleted meanwhile.
        let folder = FileManager.default.fileExists(atPath: folder) ? folder : home
        session.screen.start([LocalShell.path], name: LocalShell.name, environment: Self.withTerminal(LocalShell.environment(home: home)), folder: folder)
        updatePlaces()
    }

    /// The system doesn't say when a shell changes its folder, so the page asks now and then.
    func updatePlaces() {
        for session in sessions where session.isLocal && session.phase == .running {
            let folder = session.screen.folder.map { $0 == NSHomeDirectory() ? "~" : ($0 as NSString).lastPathComponent }
            let new = [session.screen.runningProgram, folder].compactMap(\.self).joined(separator: " in ")
            if new != session.place { session.place = new }
        }
    }

    private static func withTerminal(_ environment: [String: String]) -> [String: String] {
        environment.merging(["TERM": "xterm-256color", "COLORTERM": "truecolor"]) { $1 }
    }

    /// In a new tab, or in that of an ended session.
    func open(_ alias: String, _ arguments: [String], keeper: SessionKeeper?, agent: PrivateAgent?, home: String, in old: TerminalSession? = nil, waiting: TerminalSession.Waiting? = nil) {
        let session = prepare(alias, isLocal: false, in: old, waiting: waiting)
        session.keeper = keeper
        session.agent = agent
        var environment = Self.withTerminal(ShellRunner.baseEnvironment(home: home))
        environment["LANG"] = ProcessInfo.processInfo.environment["LANG"] ?? environment["LANG"]
        session.screen.start(arguments, environment: environment, folder: home)
    }

    private func prepare(_ alias: String, isLocal: Bool, in old: TerminalSession?, waiting: TerminalSession.Waiting?) -> TerminalSession {
        let session: TerminalSession
        if let old, sessions.contains(where: { $0.id == old.id }) {
            session = old
            session.screen = TerminalScreen()
            session.phase = .running
            session.title = ""
        } else {
            session = TerminalSession(alias: alias, isLocal: isLocal)
            sessions.append(session)
        }
        session.start = .now
        if let waiting { session.waiting = waiting }
        let screen = session.screen
        screen.onTitle = { [weak session] title in session?.title = String(title.filter { !$0.isNewline }.prefix(60)) }
        screen.onEnd = { [weak self, weak session, weak screen] code in
            guard let self, let session, session.screen === screen else { return }
            session.phase = .ended(code)
            dropAgent(of: session)
            // Left with `exit`. Anything else stays to be read. A shell of this Mac ends with the code of its
            // last command, which says nothing, unless it couldn't even start.
            if code == 0 || (session.isLocal && code != nil && session.start.duration(to: .now) > .seconds(2)) { remove(session) }
        }
        selectedID = session.id
        return session
    }

    /// Asks first if it is still connected.
    func close(_ session: TerminalSession) {
        if busySessions.contains(where: { $0.id == session.id }) {
            let alert = NSAlert()
            alert.messageText = session.isLocal ? "Close this tab?" : "Close the connection to “\(session.alias)”?"
            alert.informativeText = session.isLocal ? "“\(session.screen.runningProgram ?? "A program")” is still running in it and will stop." : session.keeper.map { "\($0.program.rawValue) keeps your programs running on the server." } ?? "Programs you started there may stop."
            alert.addButton(withTitle: "Close")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        session.screen.stop()
        dropAgent(of: session)
        remove(session)
    }

    private func remove(_ session: TerminalSession) {
        guard let index = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        sessions.remove(at: index)
        if selectedID == session.id { selectedID = sessions.isEmpty ? nil : sessions[min(index, sessions.count - 1)].id }
    }

    private func dropAgent(of session: TerminalSession) {
        guard let agent = session.agent else { return }
        session.agent = nil
        Task { await agent.stop() }
    }

    func selectAdjacent(_ step: Int) {
        guard let index = sessions.firstIndex(where: { $0.id == selectedID }) else { return }
        selectedID = sessions[(index + step + sessions.count) % sessions.count].id
    }

    func applySettings() { sessions.forEach { $0.screen.applySettings() } }

    func changeSize(by step: Double) {
        UserDefaults.standard.set((TerminalSettings.size + step).clamped(to: TerminalSettings.sizes), forKey: SettingKey.terminalFontSize)
        applySettings()
    }
}
