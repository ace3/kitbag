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
    let alias: String
    var waiting: Waiting?
    fileprivate(set) var keeper: SessionKeeper?
    /// What the server calls it. Not to be trusted, so it is only shown next to the host's own name.
    fileprivate(set) var title = ""
    fileprivate(set) var phase = Phase.running
    fileprivate(set) var screen = TerminalScreen()
    @ObservationIgnored fileprivate var agent: PrivateAgent?

    fileprivate init(alias: String) { self.alias = alias }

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
    var runningCount: Int { sessions.count { $0.phase == .running } }

    /// In a new tab, or in that of an ended session.
    func open(_ alias: String, _ arguments: [String], keeper: SessionKeeper?, agent: PrivateAgent?, home: String, in old: TerminalSession? = nil, waiting: TerminalSession.Waiting? = nil) {
        let session: TerminalSession
        if let old, sessions.contains(where: { $0.id == old.id }) {
            session = old
            session.screen = TerminalScreen()
            session.phase = .running
            session.title = ""
        } else {
            session = TerminalSession(alias: alias)
            sessions.append(session)
        }
        session.keeper = keeper
        session.agent = agent
        if let waiting { session.waiting = waiting }
        let screen = session.screen
        screen.onTitle = { [weak session] title in session?.title = String(title.filter { !$0.isNewline }.prefix(60)) }
        screen.onEnd = { [weak self, weak session, weak screen] code in
            guard let self, let session, session.screen === screen else { return }
            session.phase = .ended(code)
            dropAgent(of: session)
            // Left with `exit`. Anything else stays to be read.
            if code == 0 { remove(session) }
        }
        var environment = ShellRunner.baseEnvironment(home: home)
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        environment["LANG"] = ProcessInfo.processInfo.environment["LANG"] ?? environment["LANG"]
        screen.start(arguments, environment: environment, folder: home)
        selectedID = session.id
    }

    /// Asks first if it is still connected.
    func close(_ session: TerminalSession) {
        if session.phase == .running {
            let alert = NSAlert()
            alert.messageText = "Close the connection to “\(session.alias)”?"
            alert.informativeText = session.keeper.map { "\($0.program.rawValue) keeps your programs running on the server." } ?? "Programs you started there may stop."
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
