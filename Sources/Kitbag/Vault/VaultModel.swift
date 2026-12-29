import AppKit
import RemoteFiles
import SSHRuntime
import SSHVault
import SwiftUI

/// Where the encrypted vault is kept in sync.
enum SyncPlace: Codable, Hashable {
    case off
    case folder(String)
    case s3(S3Store)

    var store: (any VaultStore)? {
        switch self {
        case .off: nil
        case .folder(let path): FolderStore(folder: URL(fileURLWithPath: path))
        case .s3(let store): store
        }
    }
}

/// The key vault of this Mac: its file, its lock, the keys lent to ssh-agent, and its sync.
@Observable
final class VaultModel {
    enum Phase { case none, locked, unlocked }
    enum SyncState: Equatable {
        case idle, syncing
        case done(Date)
        case failed(String)
        /// The stored vault needs a password this app doesn't have.
        case needsPassword(isOther: Bool)
    }

    private(set) var phase: Phase
    private(set) var items: [VaultItem] = []
    private(set) var secrets: [Secret] = []
    private(set) var logins: [Login] = []
    /// What agents may see, with everything inside.
    private(set) var sharedFolders: [String] = []
    private(set) var sharedHosts: [String] = []
    @ObservationIgnored var onLock: [() -> Void] = []
    /// Once ssh-agent has the keys.
    @ObservationIgnored var onUnlock: () -> Void = {}
    /// The open secret. Gone when the vault locks, because it holds readable values.
    var draft: SecretDraft?
    /// What to do once the user has agreed to lose the draft's changes.
    var afterDiscarding: (() -> Void)?
    /// What to do once the user has agreed to the file format that older versions refuse.
    var afterUpgrading: (() -> Void)?
    var isImporting = false
    /// The same three for logins.
    var loginDraft: LoginDraft?
    var afterDiscardingLogin: (() -> Void)?
    var afterUpgradingForLogins: (() -> Void)?
    /// Fingerprints of the keys ssh can use now.
    private(set) var available: Set<String> = []
    private(set) var hasAgent = true
    private(set) var isBusy = false
    private(set) var syncState = SyncState.idle
    private(set) var place: SyncPlace
    var notice: Notice?

    @ObservationIgnored private var vault: Vault?
    @ObservationIgnored private var lockTask: Task<Void, Never>?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let agent: KeyAgent
    private let folder: URL
    /// `~/.ssh/vault`, where hosts find the public keys.
    let publicFolder: URL
    /// Whether the vault of SSH Editor, which was copied, is still there.
    var hasOldCopy: Bool { FileManager.default.fileExists(atPath: oldFile.path) }
    private let oldFile: URL
    private var file: URL { folder.appending(path: "vault.json") }
    /// The vault as it was before its first secret, for going back to an older version of the app.
    private var beforeSecrets: URL { folder.appending(path: "before-secrets.json") }
    private var beforeLogins: URL { folder.appending(path: "before-logins.json") }

    init(home: String, defaults: UserDefaults) {
        self.defaults = defaults
        folder = URL(fileURLWithPath: home).appending(path: "Library/Application Support/Kitbag/Vault")
        oldFile = DataMove.oldVault(home: home)
        publicFolder = URL(fileURLWithPath: home).appending(path: ".ssh/vault")
        var socket: String?
        #if DEBUG
        // A test must never reach the user's agent, not even by forgetting to name its own.
        let environment = ProcessInfo.processInfo.environment
        socket = environment["KITBAG_AGENT"] ?? environment["KITBAG_HOME"].map { "\($0)/no-agent" }
        #endif
        agent = KeyAgent(socket: socket)
        phase = FileManager.default.fileExists(atPath: folder.appending(path: "vault.json").path) ? .locked : .none
        place = defaults.data(forKey: SettingKey.vaultSync).flatMap { try? JSONDecoder().decode(SyncPlace.self, from: $0) } ?? .off
    }

    // MARK: Opening and locking

    /// Hours the keys stay usable after unlocking; 0 is until the vault is locked or the Mac restarts.
    var hours: Int {
        get {
            access(keyPath: \.hours)
            return defaults.object(forKey: SettingKey.vaultHours) as? Int ?? 8
        }
        set {
            withMutation(keyPath: \.hours) { defaults.set(newValue, forKey: SettingKey.vaultHours) }
            Task { await lend(again: true) }
        }
    }

    func create(password: String) async {
        await perform("Create the Vault") {
            let new = try await Task.detached { try Vault(newWithPassword: password) }.value
            try self.keep(new)
            await self.opened()
        }
    }

    func unlock(password: String) async {
        let file = file
        await perform("Unlock") {
            self.vault = try await Task.detached { try Vault(data: Data(contentsOf: file), password: password) }.value
            await self.opened()
        }
        if phase == .unlocked { await sync() }
    }

    /// Takes a vault that another Mac stored.
    func open(_ place: SyncPlace, password: String) async -> Bool {
        guard phase == .none, let store = place.store else { return false }
        await perform("Open the Vault") {
            let new = try await Task.detached {
                guard let remote = try await store.read() else { throw SyncError.failed("There is no vault there yet.") }
                return try Vault(data: remote.data, password: password)
            }.value
            try self.keep(new)
            self.setPlace(place)
            await self.opened()
        }
        return phase == .unlocked
    }

    private func opened() async {
        phase = .unlocked
        publish()
        await lend(again: true)
        onUnlock()
    }

    /// Forgets the keys here and in the agent.
    func lock() async {
        lockTask?.cancel()
        vault = nil
        items = []
        secrets = []
        logins = []
        sharedFolders = []
        sharedHosts = []
        onLock.forEach { $0() }
        (draft, afterDiscarding, afterUpgrading, isImporting) = (nil, nil, nil, false)
        (loginDraft, afterDiscardingLogin, afterUpgradingForLogins) = (nil, nil, nil)
        if phase == .unlocked { phase = .locked }
        syncState = .idle
        let lent = self.lent
        for (fingerprint, key) in lent {
            do {
                try await agent.remove(key)
                self.lent[fingerprint] = nil
            } catch { notice = Notice(title: "A Key Is Still Available", message: "ssh-agent kept it: \(explain(error)) Restarting the Mac removes it.") }
        }
        await refresh()
    }

    /// Keys from before the app was last quit, which the agent still has.
    var leftInAgent: Int {
        access(keyPath: \.leftInAgent)
        return phase == .locked ? lent.keys.count(where: available.contains) : 0
    }

    // MARK: ssh-agent

    /// Public keys this app put in the agent, by fingerprint, so locking never removes someone else's.
    private var lent: [String: String] {
        get { defaults.dictionary(forKey: SettingKey.vaultLent) as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: SettingKey.vaultLent) }
    }

    /// Looks at what the agent has now. Keys expire there by themselves.
    func refresh() async {
        let found = await agent.fingerprints()
        hasAgent = found != nil
        available = found ?? []
    }

    /// Gives the agent every key it lacks, and with `again` a fresh time limit for those already there.
    func lend(again: Bool = false) async {
        guard phase == .unlocked else { return }
        await refresh()
        guard hasAgent else { return }
        let lendable = items.filter { !$0.asksFirst }, wanted = Set(lendable.map(\.fingerprint)), lifetime: Duration? = hours == 0 ? nil : .seconds(hours * 3600)
        for (fingerprint, key) in lent where !wanted.contains(fingerprint) {
            try? await agent.remove(key)
            lent[fingerprint] = nil
        }
        for item in lendable {
            let isThere = available.contains(item.fingerprint)
            // Added by something else, which decides how long it stays.
            if isThere, lent[item.fingerprint] == nil || !again { continue }
            do {
                try await agent.add(item, lifetime: lifetime)
                lent[item.fingerprint] = item.publicKey
            } catch { notice = Notice(title: "“\(item.name)” Can’t Be Used", message: explain(error)) }
        }
        await refresh()
        guard again else { return }
        lockTask?.cancel()
        lockTask = lifetime.map { lifetime in
            Task { [weak self] in
                try? await Task.sleep(for: lifetime)
                if !Task.isCancelled { await self?.lock() }
            }
        }
    }

    // MARK: Keys

    /// A name for a file's key: letters, numbers, `.`, `_` and `-`, and not in use.
    func freeName(for path: String) -> String {
        var name = (path as NSString).lastPathComponent
        for ending in [".pem", ".key", ".txt"] where name.lowercased().hasSuffix(ending) { name = String(name.dropLast(ending.count)) }
        name = String(name.map { Vault.isValidName("a\($0)") ? $0 : "-" }.prefix(80)).trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        if name.isEmpty { name = "key" }
        let used = Set(items.map { $0.name.lowercased() })
        var free = name, number = 2
        while used.contains(free.lowercased()) { free = "\(name)-\(number)"; number += 1 }
        return free
    }

    /// Returns `false` when the key's passphrase is needed first.
    func add(file path: String, passphrase: String?) async -> Bool {
        var needsPassphrase = false
        let name = freeName(for: path)
        await change("Add the Key") { vault in
            do {
                let pair = try await KeyPair.read(path, passphrase: passphrase)
                try vault.add(name: name, pair)
                await MainActor.run { self.origins[path] = VaultItem.fingerprint(ofPublicKey: pair.publicKey) }
            } catch KeyError.needsPassphrase {
                await MainActor.run { needsPassphrase = true }
            }
        }
        return !needsPassphrase
    }

    func generate(name: String) async {
        await change("Make the Key") { try $0.add(name: name, .generate(comment: name)) }
    }

    func delete(_ item: VaultItem) async { await change("Delete the Key") { try $0.delete(item.id) } }

    func changePassword(from old: String, to new: String) async -> Bool {
        var isDone = false
        await change("Change the Password") { vault in
            guard vault.isPassword(old) else { throw VaultError.wrongPassword }
            try vault.setPassword(new)
            await MainActor.run { isDone = true }
        }
        // The copies from before still open with the old password.
        if isDone { for copy in [folder.appending(path: "previous.json"), beforeSecrets, beforeLogins] { try? FileManager.default.removeItem(at: copy) } }
        return isDone
    }

    /// Where keys came from. Files in Downloads can't be recognized by their contents without a prompt.
    var origins: [String: String] {
        get {
            access(keyPath: \.origins)
            return defaults.dictionary(forKey: SettingKey.vaultOrigins) as? [String: String] ?? [:]
        }
        set { withMutation(keyPath: \.origins) { defaults.set(newValue, forKey: SettingKey.vaultOrigins) } }
    }

    func item(for key: SSHKey) -> VaultItem? {
        let fingerprint = key.fingerprint ?? origins[key.path]
        return items.first { $0.fingerprint == fingerprint }
    }

    /// Only once the vault has exactly this file.
    func trashOriginal(_ path: String, of item: VaultItem) {
        do {
            let text = try String(contentsOfFile: path, encoding: .utf8)
            guard phase == .unlocked, text.trimmingCharacters(in: .whitespacesAndNewlines) == item.privateKey.trimmingCharacters(in: .whitespacesAndNewlines) else {
                notice = Notice(title: "The Original Stays", message: "The file isn’t the same as the key in the vault.")
                return
            }
            try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
            origins[path] = nil
        } catch { notice = Notice(title: "Can’t Move the Original to the Trash", message: explain(error)) }
    }

    /// The private key as a file again, so nobody is locked in.
    func export(_ item: VaultItem) {
        let panel = NSSavePanel()
        panel.message = "Anyone who gets this file can use the key."
        panel.nameFieldStringValue = item.name
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try? FileManager.default.removeItem(at: url)
            guard FileManager.default.createFile(atPath: url.path, contents: Data(item.privateKey.utf8), attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        } catch { notice = Notice(title: "Can’t Save the Key", message: explain(error)) }
    }

    /// Names for the host panel, also while the vault is locked.
    var publicNames: [String] {
        if phase == .unlocked { return items.map(\.name) }
        return ((try? FileManager.default.contentsOfDirectory(atPath: publicFolder.path)) ?? []).filter { $0.hasSuffix(".pub") }.map { String($0.dropLast(4)) }.sorted()
    }

    static func path(ofPublicKey name: String) -> String { "~/.ssh/vault/\(name).pub" }

    // MARK: Secrets

    /// Asks first when a secret's edits would be lost.
    /// `show` brings up the window that asks, for a choice made outside of it.
    func leaveDraft(orShow show: () -> Void = {}, then action: @escaping () -> Void) {
        guard draft?.isChanged == true else { return action() }
        show()
        afterDiscarding = action
    }

    /// Asks first when this would be the vault's first secret.
    func prepareForSecrets(then action: @escaping () -> Void) {
        if vault?.holdsSecrets == false { afterUpgrading = action } else { action() }
    }

    var holdsSecrets: Bool { vault?.holdsSecrets == true }

    /// The access key of a bucket, as a secret of its own or as a new version of the one that is there.
    func saveKeys(_ keys: S3Keys, for name: String, in old: UUID?) async -> UUID? {
        let value = JSONValue.object([.init("access_key_id", .string(keys.id)), .init("secret_access_key", .string(keys.secret))])
        if let old, secrets.contains(where: { $0.id == old }) { return await change("Save the Access Key", { try $0.setSecret(old, to: value) }) ? old : nil }
        let plain = String(name.lowercased().map { Secret.isValidPath("a\($0)") && $0 != "/" ? $0 : "-" }.prefix(80)), used = Set(secrets.map(\.path))
        var path = "s3/\(Secret.isValidPath(plain) ? plain : "bucket")", number = 2
        let first = path
        while used.contains(path) { path = "\(first)-\(number)"; number += 1 }
        return await change("Save the Access Key", { [path] in try $0.addSecret(at: path, value) }) ? secrets.first { $0.path == path }?.id : nil
    }

    func keys(in secret: UUID) throws -> S3Keys {
        guard phase == .unlocked else { throw FileError.failed("Unlock the vault first. The access key of this bucket is in it.") }
        guard let value = secrets.first(where: { $0.id == secret })?.value, case .string(let id)? = value["access_key_id"], case .string(let key)? = value["secret_access_key"] else {
            throw FileError.failed("The vault no longer has the access key of this bucket. Enter it again in the bucket’s settings.")
        }
        return S3Keys(id: id, secret: key)
    }

    func open(_ secret: Secret?) {
        guard secret?.id != draft?.id || secret == nil else { return }
        leaveDraft { self.draft = secret.map(SecretDraft.init) }
    }

    func newSecret(at path: String) {
        guard Secret.isValidPath(path) else { return fail("Make the Secret", VaultError.invalidPath) }
        guard !secrets.contains(where: { $0.path == path }) else { return fail("Make the Secret", VaultError.pathExists(path)) }
        draft = SecretDraft(newAt: path)
    }

    func save(_ draft: SecretDraft) async {
        guard draft.canSave else { return }
        let value = draft.value
        if let id = draft.id {
            guard await change("Save the Secret", { try $0.setSecret(id, to: value) }) else { return }
        } else {
            let path = draft.path
            guard await change("Save the Secret", { try $0.addSecret(at: path, value) }) else { return }
        }
        // Another one may be open by now.
        if self.draft === draft, let saved = secrets.first(where: { $0.path == draft.path }) { draft.saved(as: saved, value) }
    }

    func restore(_ version: Secret.Version, of secret: Secret) async {
        let value = version.value
        if await change("Restore the Version", { try $0.setSecret(secret.id, to: value) }), draft?.id == secret.id {
            draft = secrets.first { $0.id == secret.id }.map(SecretDraft.init)
        }
    }

    func move(_ secret: Secret, to path: String) async {
        if await change("Move the Secret", { try $0.moveSecret(secret.id, to: path) }), draft?.id == secret.id { draft?.path = path }
    }

    func delete(_ secret: Secret) async {
        if await change("Delete the Secret", { try $0.deleteSecret(secret.id) }), draft?.id == secret.id { draft = nil }
    }

    /// As a new secret, or as a new version of the one that is there.
    func importSecret(_ value: JSONValue, at path: String) async -> Bool {
        let isDone = await change("Import the Secret") { vault in
            if let known = vault.secrets.first(where: { $0.path == path }) { try vault.setSecret(known.id, to: value) } else { try vault.addSecret(at: path, value) }
        }
        if isDone { draft = secrets.first { $0.path == path }.map(SecretDraft.init) }
        return isDone
    }

    func setShared(_ folder: String, _ isShared: Bool) async { await change(isShared ? "Share the Folder" : "Stop Sharing") { try $0.setShared(folder, isShared) } }

    func setSharedHost(_ name: String, _ isShared: Bool) async { await change(isShared ? "Share the Host" : "Stop Sharing") { try $0.setSharedHost(name, isShared) } }

    func setAsksFirst(_ item: VaultItem, _ asksFirst: Bool) async { await change("Change the Key") { try $0.setAsksFirst(item.id, asksFirst) } }

    /// The keys whose public files are among these.
    func keys(at paths: [String]) -> [VaultItem] { items.filter { paths.contains(publicFolder.appending(path: "\($0.name).pub").path) } }

    func setReadableByAgents(_ secret: Secret, _ isReadable: Bool) async { await change("Change the Secret") { try $0.setReadableByAgents(secret.id, isReadable) } }

    /// For an agent, which gets the problem as an answer instead of an alert here.
    func addForAgent(path: String, value: JSONValue) async throws {
        await waitForTurn()
        defer { isBusy = false }
        _ = try await apply { try $0.addSecret(at: path, value) }
        shareLater()
    }

    // MARK: Logins

    var holdsLogins: Bool { vault?.holdsLogins == true }

    /// Asks first when a login's edits would be lost.
    func leaveLogin(orShow show: () -> Void = {}, then action: @escaping () -> Void) {
        guard loginDraft?.isChanged == true else { return action() }
        show()
        afterDiscardingLogin = action
    }

    /// Asks first when this would be the vault's first login.
    func prepareForLogins(then action: @escaping () -> Void) {
        if vault?.holdsLogins == false { afterUpgradingForLogins = action } else { action() }
    }

    func openLogin(_ login: Login?) {
        guard login == nil || login?.id != loginDraft?.id else { return }
        leaveLogin { self.loginDraft = login.map(LoginDraft.init) }
    }

    func save(_ draft: LoginDraft) async {
        guard draft.canSave else { return }
        let content = draft.content
        if let id = draft.id {
            if await change("Save the Login", { try $0.setLogin(id, to: content) }) { draft.saved(as: id, content) }
        } else {
            let known = Set(logins.map(\.id))
            guard await change("Save the Login", { try $0.addLogin(content) }) else { return }
            if let id = logins.first(where: { !known.contains($0.id) && $0.content == content })?.id { draft.saved(as: id, content) }
        }
    }

    func restore(_ version: Login.Version, of login: Login) async {
        let content = version.content
        if await change("Restore the Version", { try $0.setLogin(login.id, to: content) }), loginDraft?.id == login.id {
            loginDraft = logins.first { $0.id == login.id }.map(LoginDraft.init)
        }
    }

    func delete(_ login: Login) async {
        if await change("Delete the Login", { try $0.deleteLogin(login.id) }), loginDraft?.id == login.id { loginDraft = nil }
    }

    func setLogin(_ login: Login, shared: Bool) async { await change(shared ? "Share the Login" : "Stop Sharing") { try $0.setLogin(login.id, sharedWithAgents: shared) } }

    func setLogin(_ login: Login, readable: Bool) async { await change("Change the Login") { try $0.setLogin(login.id, readableByAgents: readable) } }

    /// For Chrome, which gets the problem as an answer instead of an alert here.
    func addFromBrowser(_ content: Login.Content) async throws {
        await waitForTurn()
        defer { isBusy = false }
        _ = try await apply { try $0.addLogin(content) }
        shareLater()
    }

    /// From a CSV file of another password manager.
    func importLogins(_ url: URL) async {
        do {
            let found = try await Task.detached { try LoginImport(String(contentsOf: url, encoding: .utf8)) }.value, new = found.new(besides: logins.map(\.content))
            guard await change("Import the Logins", { try $0.addLogins(new) }) else { return }
            let known = found.logins.count - new.count
            notice = Notice(title: new.isEmpty ? "Nothing New to Import" : new.count == 1 ? "1 Login Was Imported" : "\(new.count) Logins Were Imported", message: (known == 0 ? "" : "\(known) of the file were already here. ") + "Delete “\(url.lastPathComponent)” now, because anyone can read the passwords in it.")
        } catch { fail("Import the Logins", error) }
    }

    private func fail(_ name: String, _ error: Error) { notice = Notice(title: "Can’t \(name)", message: explain(error)) }

    // MARK: Changing and saving

    /// One thing at a time: a change made during a sync waits for it, and is not lost.
    private func waitForTurn() async {
        while isBusy { try? await Task.sleep(for: .milliseconds(30)) }
        isBusy = true
    }

    @discardableResult
    private func perform(_ name: String, _ body: () async throws -> Void) async -> Bool {
        await waitForTurn()
        defer { isBusy = false }
        do {
            try await body()
            return true
        } catch {
            fail(name, error)
            return false
        }
    }

    /// Returns whether the vault now has the change. The sync that follows runs on its own.
    @discardableResult
    private func change(_ name: String, _ edit: @escaping @Sendable (inout Vault) async throws -> Void) async -> Bool {
        var isChanged = false
        let isDone = await perform(name) { isChanged = try await self.apply(edit) }
        if isChanged { shareLater() }
        return isDone
    }

    /// Returns whether anything is different now.
    private func apply(_ edit: @escaping @Sendable (inout Vault) async throws -> Void) async throws -> Bool {
        guard let vault else { throw VaultError.locked }
        let new = try await Task.detached {
            var new = vault
            try await edit(&new)
            return new
        }.value
        // Locked meanwhile: the change is dropped, not half made.
        guard phase == .unlocked else { throw VaultError.locked }
        guard try new.data() != vault.data() else { return false }
        try keep(new)
        publish()
        return true
    }

    /// Passes a change on to ssh-agent and the other Macs.
    private func shareLater() {
        Task {
            await lend()
            await sync()
        }
    }

    /// Writes the encrypted file, and keeps the one before it.
    private func keep(_ new: Vault) throws {
        let data = try new.data(), files = FileManager.default, before = folder.appending(path: "previous.json"), next = folder.appending(path: "next.json")
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? files.removeItem(at: next)
        guard files.createFile(atPath: next.path, contents: data, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        if files.fileExists(atPath: file.path) {
            try? files.removeItem(at: before)
            try files.copyItem(at: file, to: before)
            for (isFirst, copy) in [(new.holdsSecrets && vault?.holdsSecrets == false, beforeSecrets), (new.holdsLogins && vault?.holdsLogins == false, beforeLogins)] where isFirst {
                try? files.removeItem(at: copy)
                try files.copyItem(at: file, to: copy)
            }
        }
        guard rename(next.path, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        vault = new
    }

    private func publish() {
        items = vault?.items ?? []
        secrets = vault?.secrets ?? []
        logins = vault?.logins ?? []
        sharedFolders = vault?.sharedFolders ?? []
        sharedHosts = vault?.sharedHosts ?? []
        if let draft, let id = draft.id {
            if let secret = secrets.first(where: { $0.id == id }) { draft.update(from: secret) } else if !draft.isChanged { self.draft = nil }
        }
        if let loginDraft, let id = loginDraft.id {
            if let login = logins.first(where: { $0.id == id }) { loginDraft.update(from: login) } else if !loginDraft.isChanged { self.loginDraft = nil }
        }
        do { try PublicKeyFiles.write(items, to: publicFolder) } catch { notice = Notice(title: "Can’t Write the Public Keys", message: explain(error)) }
    }

    // MARK: Sync

    func setPlace(_ place: SyncPlace) {
        self.place = place
        syncState = .idle
        defaults.set(try? JSONEncoder().encode(place), forKey: SettingKey.vaultSync)
    }

    func sync() async { await sync(joiningWith: nil) }

    /// When the app comes to the front: fetches what other Macs changed, but not every few seconds.
    func syncIfOld() async {
        await refresh()
        guard phase == .unlocked, place != .off, !isBusy else { return }
        switch syncState {
        case .done(let date) where date.timeIntervalSinceNow > -120: return
        case .syncing, .needsPassword: return
        default: await sync()
        }
    }

    /// With the stored vault's password, both are combined and that password becomes this Mac's.
    func sync(joiningWith password: String?) async {
        guard phase == .unlocked, place != .off else { return }
        await waitForTurn()
        // Both may have changed while waiting.
        guard let vault, let store = place.store else { return isBusy = false }
        syncState = .syncing
        do {
            let new = try await Task.detached {
                var new = vault
                if let password { try await new.join(store, password: password) } else { try await new.sync(with: store) }
                return new
            }.value
            if phase == .unlocked {
                if try new.data() != vault.data() { try keep(new) }
                publish()
                syncState = .done(Date())
            }
        } catch VaultError.otherVault { syncState = .needsPassword(isOther: true)
        } catch VaultError.passwordChanged { syncState = .needsPassword(isOther: false)
        } catch VaultError.wrongPassword {
            syncState = .needsPassword(isOther: false)
            notice = Notice(title: "Wrong Password", message: "It doesn’t open the stored vault.")
        } catch { syncState = .failed(explain(error)) }
        isBusy = false
        await lend()
    }

    func explain(_ error: Error) -> String {
        switch error {
        case VaultError.wrongPassword: "The password is wrong."
        case VaultError.weakPassword: "Use at least \(Vault.minimumPasswordLength) characters. Several unrelated words work well."
        case VaultError.damaged: "The vault file is damaged, or someone changed it. It was not used."
        case VaultError.tooNew: "A newer version of Kitbag made this vault. Update this one first."
        case VaultError.otherVault: "It is another vault."
        case VaultError.passwordChanged: "Its password was changed on another Mac."
        case VaultError.keyExists(let name): "The vault already has “\(name)”."
        case VaultError.locked: "The vault was locked meanwhile."
        case VaultError.invalidPath: "Use letters, numbers and . _ - @ + for the path, with a slash between its parts, such as myapp/staging/db."
        case VaultError.pathExists(let path): "The vault already has “\(path)”."
        case VaultError.noSecret: "It was deleted, maybe on another Mac."
        case VaultError.notAnObject: "A secret needs named fields: { \"name\": \"value\" }."
        case VaultError.tooLarge: "It is larger than \(Secret.maximumSize / 1024) KB."
        case VaultError.invalidName: "Use letters, numbers, dots, dashes and underscores for the name."
        case LoginImport.Problem.empty: "The file has no logins."
        case LoginImport.Problem.unknownColumns: "Its first line has to name the columns, with one called “password”."
        case LoginImport.Problem.openQuote: "It isn’t a complete CSV file: a quotation mark has no partner."
        case KeyError.wrongPassphrase: "The key’s passphrase is wrong."
        case KeyError.needsPassphrase: "The key has a passphrase."
        case KeyError.notAKey: "The file isn’t a private key that ssh understands."
        case KeyError.unreadable(let path): "\((path as NSString).lastPathComponent) can’t be read, or others can read it too. ssh wants its permissions to be 600."
        case KeyError.agent(let reason): reason
        case SyncError.missingFolder(let path): "The folder \((path as NSString).abbreviatingWithTildeInPath) isn’t there. Is Dropbox running?"
        case SyncError.missingProgram: "The aws command isn’t installed. Install it with: brew install awscli"
        case SyncError.failed(let reason): reason
        case SyncError.tooBusy, SyncError.changedMeanwhile: "Another Mac keeps changing it. Try again in a moment."
        default: error.localizedDescription
        }
    }
}
