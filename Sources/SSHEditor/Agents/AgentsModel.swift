import AgentAccess
import AppKit
import SSHRuntime
@preconcurrency import LocalAuthentication
import SSHVault
import SwiftUI
import UserNotifications

/// Agent access of this Mac: the switch, the questions to the user, and the log.
@Observable
final class AgentsModel {
    /// How long a question stays on screen.
    static let patience = Duration.seconds(120)

    private struct Question {
        let approval: Approval
        let answer: CheckedContinuation<Decision, Never>
    }

    /// The question on screen.
    private(set) var current: Approval?
    private(set) var waitingCount = 0
    private(set) var isChecking = false
    private(set) var entries: [AgentLog.Entry] = []
    /// Why agents can't reach the app although access is on.
    private(set) var problem: String?

    @ObservationIgnored private var questions: [Question] = []
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var check: LAContext?
    @ObservationIgnored private var listener: AgentListener?
    @ObservationIgnored private var service: AgentService?
    @ObservationIgnored private var lastReminder: Date?
    @ObservationIgnored private lazy var panel = ApprovalPanel(agents: self)
    @ObservationIgnored private let vault: VaultModel
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let home: String
    @ObservationIgnored private let log: AgentLog

    /// Looks up a host for a command, in the saved config.
    @ObservationIgnored var findTarget: (String) async throws -> (RemoteTarget, keys: [VaultItem]) = { _ in throw AgentError("SSH Editor is still starting.") }
    @ObservationIgnored var savedHosts: () -> Set<String> = { [] }

    init(vault: VaultModel, home: String, defaults: UserDefaults) {
        self.vault = vault
        self.home = home
        self.defaults = defaults
        log = AgentLog(file: URL(fileURLWithPath: home).appending(path: "Library/Application Support/SSH Editor/Agents/log.jsonl"))
        vault.onLock = { [weak self] in
            guard let service = self?.service else { return }
            Task { await service.forget() }
        }
    }

    // MARK: On and off

    var isOn: Bool {
        get {
            access(keyPath: \.isOn)
            return defaults.bool(forKey: SettingKey.agentAccess)
        }
        set {
            guard newValue != isOn else { return }
            withMutation(keyPath: \.isOn) { defaults.set(newValue, forKey: SettingKey.agentAccess) }
            if newValue {
                start()
                Reminders.ask()
            } else { stop() }
        }
    }

    func start() {
        refreshLog()
        guard isOn, listener == nil else { return }
        do {
            try? log.prune()
            let service = AgentService(host: self, home: home)
            listener = try AgentListener(path: AgentSocket.path(home: home)) { await service.answer(client: $0, tool: $1, arguments: $2) }
            self.service = service
            problem = nil
        } catch { problem = (error as? AgentError)?.message ?? error.localizedDescription }
    }

    /// Also ends the commands that are running.
    func stop() {
        listener?.stop()
        (listener, service, problem) = (nil, nil, nil)
        for question in questions { settle(question.approval.id, .unanswered) }
        ShellRunner.endAll()
    }

    /// Next to this app's own program.
    static var helper: String? {
        let path = Bundle.main.executableURL?.deletingLastPathComponent().appending(path: "ssheditor-mcp").path
        return path.flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil }
    }

    /// macOS runs an app that was never moved out of Downloads from a place that changes each time.
    static var isInTemporaryPlace: Bool { Bundle.main.bundlePath.contains("/AppTranslocation/") }

    func share(_ host: String, _ isShared: Bool) {
        let vault = vault
        if isShared { vault.prepareForSecrets { Task { await vault.setSharedHost(host, true) } } } else { Task { await vault.setSharedHost(host, false) } }
    }

    // MARK: Asking

    private func showNext() {
        waitingCount = max(0, questions.count - 1)
        guard current == nil, let next = questions.first?.approval else {
            if questions.isEmpty { panel.close() }
            return
        }
        current = next
        panel.show()
        timer = Task {
            try? await Task.sleep(for: Self.patience)
            if !Task.isCancelled { settle(next.id, .unanswered) }
        }
    }

    private func settle(_ id: UUID, _ decision: Decision) {
        guard let index = questions.firstIndex(where: { $0.approval.id == id }) else { return }
        let question = questions.remove(at: index)
        if current?.id == id {
            timer?.cancel()
            check?.invalidate()
            (current, check, isChecking) = (nil, nil, false)
        }
        question.answer.resume(returning: decision)
        showNext()
    }

    func deny(_ approval: Approval) { settle(approval.id, .denied) }

    /// The question stays when the fingerprint isn't recognized or the check is cancelled.
    func allow(_ approval: Approval, remember: Bool) {
        guard current?.id == approval.id, !isChecking else { return }
        isChecking = true
        Task {
            let context = LAContext()
            check = context
            let isUser = await UserCheck.isPresent("allow what the agent asked for", context)
            guard current?.id == approval.id else { return }
            (check, isChecking) = (nil, false)
            if isUser { settle(approval.id, .allowed(remember: remember)) }
        }
    }

    // MARK: Log

    func refreshLog() { entries = log.entries() }

    func clearLog() {
        try? log.clear()
        refreshLog()
    }
}

extension AgentsModel: nonisolated AgentHost {
    func vault() async -> VaultAccess {
        // A request may still be on its way when access is turned off.
        isOn && vault.phase == .unlocked ? .open(secrets: vault.secrets + vault.logins.filter(\.isShared).map { $0.asSecret() }, sharedFolders: vault.sharedFolders) : .locked
    }

    func ask(_ approval: Approval) async -> Decision {
        await withTaskCancellationHandler {
            await withCheckedContinuation { answer in
                guard isOn, !Task.isCancelled else { return answer.resume(returning: .unanswered) }
                questions.append(Question(approval: approval, answer: answer))
                showNext()
            }
        } onCancel: { Task { @MainActor in self.settle(approval.id, .unanswered) } }
    }

    func hosts() async throws -> [String] {
        let saved = savedHosts()
        return vault.sharedHosts.filter(saved.contains)
    }

    func target(of host: String) async throws -> (RemoteTarget, keys: [VaultItem]) { try await findTarget(host) }

    func add(path: String, value: JSONValue) async throws {
        do { try await vault.addForAgent(path: path, value: value) } catch { throw AgentError(vault.explain(error)) }
    }

    func wantsUnlock(client: String) async {
        // An agent that keeps trying must not fill the screen.
        if let lastReminder, lastReminder.timeIntervalSinceNow > -300 { return }
        lastReminder = Date()
        Reminders.show(title: "The vault is locked", text: "An agent that calls itself “\(client)” asked for something. Unlock the vault if you want to let it.")
    }

    func log(_ entry: AgentLog.Entry) async {
        // The same question again and again is one line, unless a secret was used.
        if let last = entries.first, ![.approved, .remembered].contains(entry.outcome), last.date.timeIntervalSinceNow > -60 {
            var same = entry
            (same.id, same.date) = (last.id, last.date)
            if same == last { return }
        }
        do { try log.add(entry) } catch { problem = "The log can’t be written: \(error.localizedDescription)" }
        refreshLog()
    }
}

/// Notifications, which only an app bundle can have.
enum Reminders {
    private final class Delegate: NSObject, UNUserNotificationCenterDelegate {
        nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
            await MainActor.run {
                SSHEditorApp.model.openWindow()
                SSHEditorApp.model.page = .vault
            }
        }

        nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .list] }
    }

    private static let delegate = Delegate()
    private static let center: UNUserNotificationCenter? = {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        let center = UNUserNotificationCenter.current()
        center.delegate = delegate
        return center
    }()

    /// Early, because a click on one can be what starts the app.
    static func prepare() { _ = center }

    static func ask() { Task { _ = try? await center?.requestAuthorization(options: [.alert]) } }

    static func show(title: String, text: String) {
        let content = UNMutableNotificationContent()
        (content.title, content.body) = (title, text)
        center?.add(UNNotificationRequest(identifier: "locked", content: content, trigger: nil))
    }
}
