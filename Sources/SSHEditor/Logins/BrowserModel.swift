import AgentAccess
import AppKit
import BrowserAccess
import SSHVault

/// Fills logins in Chrome: the switch, the files Chrome needs, and the answers to the extension.
@Observable @MainActor
final class BrowserModel: BrowserHost {
    private(set) var problem: String?
    @ObservationIgnored var showVault: () -> Void = {}
    @ObservationIgnored private var listener: AgentListener?
    private let vault: VaultModel
    private let home: String
    private let defaults: UserDefaults
    /// A copy, because Chrome loads the extension from a folder, and one inside an app is hard to choose.
    let extensionFolder: URL

    init(vault: VaultModel, home: String, defaults: UserDefaults) {
        (self.vault, self.home, self.defaults) = (vault, home, defaults)
        extensionFolder = URL(fileURLWithPath: home).appending(path: "Library/Application Support/SSH Editor/Chrome Extension")
    }

    static var helper: String? { Bundle.main.url(forAuxiliaryExecutable: "ssheditor-browser")?.path }

    var isOn: Bool {
        get {
            access(keyPath: \.isOn)
            return defaults.bool(forKey: SettingKey.browserAccess)
        }
        set {
            withMutation(keyPath: \.isOn) { defaults.set(newValue, forKey: SettingKey.browserAccess) }
            stop()
            if newValue { start() } else { try? FileManager.default.removeItem(at: BrowserLink.manifest(home: home)) }
        }
    }

    func start() {
        guard isOn, listener == nil else { return }
        problem = nil
        guard let helper = Self.helper else { return problem = "The helper is missing from the app. Install SSH Editor again." }
        guard !AgentsModel.isInTemporaryPlace else { return problem = "Move SSH Editor to your Applications folder and open it from there first. macOS is running it from a temporary place." }
        var checksBrowser = true
        #if DEBUG
        // A test's browser isn't signed by Google.
        let environment = ProcessInfo.processInfo.environment
        if environment["SSHEDITOR_HOME"] != nil, environment["SSHEDITOR_BROWSER"] == "any" { checksBrowser = false }
        #endif
        do {
            // Each time, because the app may have moved or been updated.
            try prepareFiles(helper)
            let service = BrowserService(host: self), checks = checksBrowser
            listener = try AgentListener(path: BrowserLink.socket(home: home), accepts: { BrowserLink.isFromChrome($0, helper: helper, checksBrowser: checks) }) { _, request, arguments in
                await service.answer(request, arguments)
            }
        } catch let error as AgentError { problem = error.message } catch { problem = "SSH Editor can’t listen for Chrome: \(error.localizedDescription)" }
    }

    func stop() {
        listener?.stop()
        listener = nil
        problem = nil
    }

    private func prepareFiles(_ helper: String) throws {
        let files = FileManager.default, manifest = BrowserLink.manifest(home: home), text = Data(BrowserLink.manifestText(helper: helper).utf8)
        if (try? Data(contentsOf: manifest)) != text {
            try files.createDirectory(at: manifest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: manifest, options: .atomic)
        }
        guard let source = Bundle.main.url(forResource: "Extension", withExtension: nil) else { throw AgentError("The extension is missing from the app. Install SSH Editor again.") }
        guard !files.contentsEqual(atPath: source.path, andPath: extensionFolder.path) else { return }
        // Files are replaced inside the folder, so Chrome's link to it stays good.
        try files.createDirectory(at: extensionFolder, withIntermediateDirectories: true)
        for name in try files.contentsOfDirectory(atPath: source.path) {
            let target = extensionFolder.appending(path: name)
            try? files.removeItem(at: target)
            try files.copyItem(at: source.appending(path: name), to: target)
        }
    }

    // MARK: Answers

    func logins() async -> [Login]? { isOn && vault.phase == .unlocked ? vault.logins : nil }

    func add(_ content: Login.Content) async throws {
        guard vault.holdsLogins else { throw AgentError("Make your first login in SSH Editor. It has to update the vault for that.") }
        do { try await vault.addFromBrowser(content) } catch { throw AgentError(vault.explain(error)) }
    }

    func copy(_ text: String) async { SecretClipboard.copy(text) }

    func showUnlock() async { showVault() }
}
