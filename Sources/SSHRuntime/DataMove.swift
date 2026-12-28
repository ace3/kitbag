import Foundation

/// Kitbag was called SSH Editor before version 1.7. This brings over what that app kept on this Mac.
/// Everything is copied, never moved, so the older app still works.
public enum DataMove {
    public enum Problem: Error, Equatable {
        /// The copy of this file isn't like the original.
        case differs(String)
    }

    static let oldSettings = "io.github.ace3.ssheditor"
    /// Set once the settings are here, so that ones the user removes later don't come back.
    static let doneKey = "movedFromSSHEditor"

    private static func folder(_ name: String, _ home: String) -> URL { URL(fileURLWithPath: home).appending(path: "Library/Application Support/\(name)") }

    /// Where the older app keeps its vault.
    public static func oldVault(home: String) -> URL { folder("SSH Editor", home).appending(path: "Vault/vault.json") }

    /// Whether there are files to copy: the older app has some, and this one has none yet.
    public static func isNeeded(home: String) -> Bool {
        var isFolder: ObjCBool = false
        return !FileManager.default.fileExists(atPath: folder("Kitbag", home).path) && FileManager.default.fileExists(atPath: folder("SSH Editor", home).path, isDirectory: &isFolder) && isFolder.boolValue
    }

    /// Copies the vault, the backups and the agents' log. All of it arrives, or nothing does.
    /// Returns whether there was something to copy.
    @discardableResult
    public static func copyFiles(home: String) throws -> Bool {
        guard isNeeded(home: home) else { return false }
        let files = FileManager.default, new = folder("Kitbag", home), draft = folder("Kitbag.incomplete", home)
        // Left behind when an earlier try was cut off.
        if files.fileExists(atPath: draft.path) { try files.removeItem(at: draft) }
        do {
            // Chrome's extension is written again when it is needed.
            try copy(folder("SSH Editor", home).resolvingSymlinksInPath(), to: draft, without: ["Chrome Extension"])
            guard rename(draft.path, new.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        } catch {
            try? files.removeItem(at: draft)
            throw error
        }
        return true
    }

    private static func copy(_ source: URL, to target: URL, without skipped: Set<String> = []) throws {
        let files = FileManager.default
        try files.createDirectory(at: target, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        for name in try files.contentsOfDirectory(atPath: source.path) where !skipped.contains(name) {
            let from = source.appending(path: name), to = target.appending(path: name)
            switch try files.attributesOfItem(atPath: from.path)[.type] as? FileAttributeType {
            case .typeDirectory: try copy(from, to: to)
            case .typeRegular:
                try files.copyItem(at: from, to: to)
                guard files.contentsEqual(atPath: from.path, andPath: to.path) else { throw Problem.differs(name) }
            // Sockets belong to the running app.
            default: continue
            }
        }
    }

    /// Copies the settings once. `domain` is this app's own; what is already set there stays.
    public static func copySettings(to defaults: UserDefaults, domain: String) { copySettings(from: oldSettings, to: defaults, domain: domain) }

    static func copySettings(from old: String, to defaults: UserDefaults, domain: String) {
        let own = defaults.persistentDomain(forName: domain) ?? [:]
        guard own[doneKey] == nil else { return }
        for (key, value) in defaults.persistentDomain(forName: old) ?? [:] where own[key] == nil { defaults.set(value, forKey: key) }
        defaults.set(true, forKey: doneKey)
    }
}
