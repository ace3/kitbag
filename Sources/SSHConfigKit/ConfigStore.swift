import CryptoKit
import Darwin
import Foundation

/// The settings ssh would use for a host: option name to its values, in ssh's order.
public typealias EffectiveSettings = [String: [String]]

/// Asks ssh for a host's settings using the given config file.
public protocol EffectiveSettingsReader: Sendable {
    func settings(for alias: String, configPath: String) async throws -> EffectiveSettings
}

/// ssh rejected the config.
public struct ConfigRejected: Error, Equatable, Sendable {
    public let message: String
    public init(message: String) { self.message = message }
}

public enum ConfigSaveError: Error, Equatable {
    /// Another program changed these files after they were loaded.
    case changedOnDisk([String])
    /// ssh rejects the new version.
    case invalid(String)
    /// These hosts change too, and were not confirmed.
    case unconfirmedHosts([String])
    /// `Match exec` commands ssh would run while checking, not approved yet.
    case unapprovedCommands([String])
    /// Files that belong to a script.
    case managed([String])
    case writeFailed(path: String, reason: String)
}

public struct HostEffect: Hashable, Sendable {
    public struct Change: Hashable, Sendable {
        public let option: String
        public let before: [String]
        public let after: [String]
    }

    public let alias: String
    public let changes: [Change]
}

public struct FileDiff: Hashable, Sendable {
    public struct Line: Hashable, Sendable {
        public enum Kind: Sendable { case removed, added }
        public let kind: Kind
        /// Counted from 1, in the old file for removed lines and the new one for added lines.
        public let number: Int
        public let text: String
        /// The `Host` or `Match` line it is under, if any.
        public let section: String?
    }

    public let path: String
    public let lines: [Line]
}

/// Everything a save would do, worked out before anything is written.
public struct SavePlan: Sendable {
    public let diffs: [FileDiff]
    /// Hosts whose settings change.
    public let effects: [HostEffect]
    /// Names that work before and not after, and the other way round.
    public let removedAliases: [String]
    public let addedAliases: [String]
    /// What ssh says about the new version, if it rejects it.
    public let rejection: String?
    /// ssh already rejected the old version, so effects are unknown.
    public let wasAlreadyRejected: Bool
    let documents: [String: ConfigDocument]
    /// Every file as it was when this was worked out. A save is refused if any of them has changed.
    let base: [String: SHA256.Digest?]

    public var affectedHosts: Set<String> { Set(effects.map(\.alias)).union(removedAliases).union(addedAliases) }
}

/// A config and what its files held on disk when it was read. Edits and saves are tied to one of these,
/// so a later read can never make an old edit look current.
public struct LoadedConfig: Sendable {
    public let config: ConfigSet
    /// `nil` for a file that didn't exist.
    let digests: [String: SHA256.Digest?]

    public init(rootPath: String, home: String = NSHomeDirectory()) throws {
        var digests: [String: SHA256.Digest?] = [:]
        config = try ConfigSet(rootPath: rootPath, home: home) { path in
            let data = try ConfigSet.readFile(path)
            digests.updateValue(data.map { SHA256.hash(data: $0) }, forKey: path)
            return data
        }
        self.digests = digests
    }

    /// Files that are no longer as they were read.
    public func changedOnDisk() -> [String] { Self.changed(since: digests) }

    static func changed(since digests: [String: SHA256.Digest?]) -> [String] {
        digests.filter { path, digest in (try? ConfigSet.readFile(path)).map { SHA256.hash(data: $0) } != digest }.keys.sorted()
    }
}

/// Loads a config with its includes, and saves changes without losing anything on the way.
public actor ConfigStore {
    public let rootPath: String
    private let home: String
    private let backups: BackupStore
    private let reader: any EffectiveSettingsReader
    /// Folders whose files belong to a script and are not to be edited.
    private let managedFolders: [String]
    public private(set) var loaded: LoadedConfig
    public var current: ConfigSet { loaded.config }

    /// Called before each file is put in place. Tests use it to make a save fail halfway.
    var willReplace: (@Sendable (String) throws -> Void)?
    func setWillReplace(_ hook: (@Sendable (String) throws -> Void)?) { willReplace = hook }

    public init(rootPath: String, home: String = NSHomeDirectory(), backupFolder: URL, reader: any EffectiveSettingsReader, managedFolders: [String] = []) throws {
        self.rootPath = rootPath
        self.home = home
        self.reader = reader
        self.managedFolders = managedFolders
        backups = BackupStore(folder: backupFolder)
        loaded = try LoadedConfig(rootPath: rootPath, home: home)
    }

    @discardableResult
    public func reload() throws -> ConfigSet {
        loaded = try LoadedConfig(rootPath: rootPath, home: home)
        return current
    }

    /// Files that are no longer as they were loaded.
    public func changedOnDisk() -> [String] { loaded.changedOnDisk() }

    // MARK: Planning

    /// Works out what saving these documents would change, by asking ssh about every host twice.
    /// `loaded` is what the documents were edited from; by default, the last read of this store.
    public func plan(_ documents: [String: ConfigDocument], from loaded: LoadedConfig? = nil, approvedCommands: Set<String> = []) async throws -> SavePlan {
        // A restored backup can hold files the config no longer includes. Compare those with the disk.
        let loaded = loaded ?? self.loaded, current = loaded.config
        var originals: [String: ConfigDocument] = [:], base = loaded.digests
        for path in documents.keys {
            if let document = current.document(at: path) {
                originals[path] = document
            } else {
                let data = try ConfigSet.readFile(path)
                base.updateValue(data.map { SHA256.hash(data: $0) }, forKey: path)
                originals[path] = data.map { ConfigDocument(data: $0) }
            }
        }
        let changed = documents.filter { path, document in originals[path] != document }
        let managed = changed.keys.filter { path in managedFolders.contains { path.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") } }
        guard managed.isEmpty else { throw ConfigSaveError.managed(managed.sorted()) }
        let next = try current.replacing(changed)
        let unapproved = current.matchCommands.union(next.matchCommands).subtracting(approvedCommands)
        guard unapproved.isEmpty else { throw ConfigSaveError.unapprovedCommands(unapproved.sorted()) }

        let folder = FileManager.default.temporaryDirectory.appending(path: "ssheditor-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let oldPath = try stage(current, in: folder.appending(path: "old"))
        let newPath = try stage(next, in: folder.appending(path: "new"))

        // One name that no section mentions stands for every host outside the config.
        let probe = "ssheditor-unlisted-host"
        let oldNames = current.aliases, newNames = next.aliases
        var seen = Set<String>()
        let names = (oldNames + newNames + current.matchNames + next.matchNames + [probe]).filter { !$0.hasPrefix("-") && seen.insert($0).inserted }
        let old = await read(names, oldPath), new = await read(names, newPath)

        let rejection = new.values.compactMap { if case .failure(let error) = $0 { error.message } else { nil } }.sorted().first
        let oldRejected = old.values.contains { if case .failure = $0 { true } else { false } }
        var effects: [HostEffect] = []
        for name in names {
            guard case .success(let before)? = old[name], case .success(let after)? = new[name], before != after else { continue }
            let changes = Set(before.keys).union(after.keys).sorted().compactMap { key in
                before[key] == after[key] ? nil : HostEffect.Change(option: key, before: before[key] ?? [], after: after[key] ?? [])
            }
            effects.append(HostEffect(alias: name == probe ? "hosts not in this file" : name, changes: changes))
        }
        return SavePlan(
            diffs: changed.keys.sorted().map { Self.diff($0, originals[$0] ?? ConfigDocument(""), changed[$0]!) },
            effects: effects,
            removedAliases: oldNames.filter { !newNames.contains($0) },
            addedAliases: newNames.filter { !oldNames.contains($0) },
            rejection: rejection.map { $0.replacingOccurrences(of: newPath, with: rootPath) },
            wasAlreadyRejected: oldRejected,
            documents: changed,
            base: base
        )
    }

    /// Writes a copy of the whole set whose includes point at the copies, so a version that isn't saved
    /// yet can be given to ssh. Line numbers stay the same.
    private func stage(_ set: ConfigSet, in folder: URL) throws -> String {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let staged = Dictionary(uniqueKeysWithValues: set.paths.enumerated().map { ($1, folder.appending(path: "\($0)").path) })
        for path in set.paths {
            var document = set.document(at: path)!
            for include in set.includes where include.file == path {
                let targets = include.paths.compactMap { staged[$0] }
                try document.setValue(.list(targets.isEmpty ? [folder.appending(path: "none").path] : targets), atLine: include.line)
            }
            let created = FileManager.default.createFile(atPath: staged[path]!, contents: document.data, attributes: [.posixPermissions: 0o600])
            guard created else { throw ConfigSaveError.writeFailed(path: staged[path]!, reason: "Can’t write the temporary copy.") }
        }
        return staged[rootPath]!
    }

    private func read(_ names: [String], _ configPath: String) async -> [String: Result<EffectiveSettings, ConfigRejected>] {
        let reader = reader
        return await withTaskGroup(of: (String, Result<EffectiveSettings, ConfigRejected>).self) { group in
            var waiting = names.makeIterator(), results: [String: Result<EffectiveSettings, ConfigRejected>] = [:]
            func addNext() {
                guard let name = waiting.next() else { return }
                group.addTask {
                    do {
                        return (name, .success(try await reader.settings(for: name, configPath: configPath)))
                    } catch {
                        return (name, .failure(error as? ConfigRejected ?? ConfigRejected(message: error.localizedDescription)))
                    }
                }
            }
            for _ in 0..<8 { addNext() }
            for await (name, result) in group {
                results[name] = result
                addNext()
            }
            return results
        }
    }

    static func diff(_ path: String, _ old: ConfigDocument, _ new: ConfigDocument) -> FileDiff {
        func section(_ document: ConfigDocument, _ offset: Int) -> String? {
            document.blocks.last { $0.lines.contains(offset) || $0.scope.contains(offset) }?.headerLine.map { document.lines[$0].text.trimmingCharacters(in: .whitespaces) }
        }
        var lines: [FileDiff.Line] = []
        for change in new.lines.difference(from: old.lines) {
            switch change {
            case .remove(let offset, let line, _): lines.append(.init(kind: .removed, number: offset + 1, text: line.text, section: section(old, offset)))
            case .insert(let offset, let line, _): lines.append(.init(kind: .added, number: offset + 1, text: line.text, section: section(new, offset)))
            }
        }
        return FileDiff(path: path, lines: lines.sorted { ($0.number, $0.kind == .added ? 1 : 0) < ($1.number, $1.kind == .added ? 1 : 0) })
    }

    // MARK: Saving

    /// Writes a plan. `confirmedHosts` are the hosts the person knows will change; any other affected
    /// host stops the save.
    @discardableResult
    public func save(_ plan: SavePlan, confirmedHosts: Set<String>) throws -> Backup? {
        guard !plan.documents.isEmpty else { return nil }
        let changed = LoadedConfig.changed(since: plan.base)
        guard changed.isEmpty else { throw ConfigSaveError.changedOnDisk(changed) }
        if let rejection = plan.rejection { throw ConfigSaveError.invalid(rejection) }
        let unconfirmed = plan.affectedHosts.subtracting(confirmedHosts)
        guard unconfirmed.isEmpty else { throw ConfigSaveError.unconfirmedHosts(unconfirmed.sorted()) }

        let paths = plan.documents.keys.sorted()
        // Every file is prepared before the first one is replaced.
        var prepared: [(path: String, target: String, temporary: String)] = []
        defer { for item in prepared { unlink(item.temporary) } }
        for path in paths {
            let target = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            prepared.append((path, target, try Self.writeTemporary(plan.documents[path]!.data, beside: target)))
        }
        let backup = try backups.add(paths.compactMap { path in try ConfigSet.readFile(path).map { (path, $0) } })

        var replaced: [(target: String, original: Data?)] = []
        do {
            for item in prepared {
                try willReplace?(item.path)
                // Once more, as close to the replacement as possible.
                let now = try ConfigSet.readFile(item.path)
                guard now.map({ SHA256.hash(data: $0) }) == plan.base[item.path] ?? nil else { throw ConfigSaveError.changedOnDisk([item.path]) }
                guard rename(item.temporary, item.target) == 0 else {
                    throw ConfigSaveError.writeFailed(path: item.path, reason: String(cString: strerror(errno)))
                }
                replaced.append((item.target, now))
            }
        } catch {
            for item in replaced.reversed() {
                if let original = item.original, let temporary = try? Self.writeTemporary(original, beside: item.target) {
                    if rename(temporary, item.target) != 0 { unlink(temporary) }
                } else if item.original == nil {
                    unlink(item.target)
                }
            }
            throw error
        }
        try reload()
        return backup
    }

    /// Writes the data to a new file in the same folder, with the original's permissions, or private if
    /// there is none.
    static func writeTemporary(_ data: Data, beside target: String) throws -> String {
        var info = stat()
        let mode = stat(target, &info) == 0 ? info.st_mode & 0o777 : 0o600
        let path = (target as NSString).deletingLastPathComponent + "/.ssheditor-\(UUID().uuidString)"
        let file = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        func failure() -> ConfigSaveError { .writeFailed(path: target, reason: String(cString: strerror(errno))) }
        guard file >= 0 else { throw failure() }
        do {
            defer { close(file) }
            try data.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    let count = write(file, bytes.baseAddress! + offset, bytes.count - offset)
                    if count < 0, errno == EINTR { continue }
                    guard count > 0 else { throw failure() }
                    offset += count
                }
            }
            guard fchmod(file, mode) == 0, fsync(file) == 0 else { throw failure() }
        } catch {
            unlink(path)
            throw error
        }
        return path
    }

    // MARK: Backups

    public func listBackups() throws -> [Backup] { try backups.all() }

    /// The documents of a backup, to be planned and saved like any other change.
    public func documents(of backup: Backup) throws -> [String: ConfigDocument] {
        try backups.contents(of: backup).mapValues { ConfigDocument(data: $0) }
    }
}
