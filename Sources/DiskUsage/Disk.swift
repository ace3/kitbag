import Foundation

/// A disk the Finder shows.
public struct Disk: Identifiable, Sendable, Equatable {
    public let name: String
    /// Where it is, such as `/` or `/Volumes/Backup`.
    public let path: String
    public let capacity: Int64
    public let free: Int64

    public var id: String { path }
    public var used: Int64 { capacity - free }
    public var isStartup: Bool { path == "/" }
    /// The startup disk has two parts: macOS itself, which is sealed, and everything else, which is here.
    public var scanned: String { isStartup ? Self.startupData : path }

    static let startupData = "/System/Volumes/Data"

    public init(name: String, path: String, capacity: Int64, free: Int64) { (self.name, self.path, self.capacity, self.free) = (name, path, capacity, free) }

    public static func all() -> [Disk] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey]
        return (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: .skipHiddenVolumes) ?? []).compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), let capacity = values.volumeTotalCapacity, capacity > 0 else { return nil }
            return Disk(name: values.volumeName ?? url.lastPathComponent, path: url.path, capacity: Int64(capacity), free: Int64(values.volumeAvailableCapacity ?? 0))
        }
        .sorted { $0.isStartup != $1.isStartup ? $0.isStartup : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The path people know: `/Users/me` rather than `/System/Volumes/Data/Users/me`. Both are the same folder.
    public static func familiar(_ path: String) -> String {
        guard path.hasPrefix(startupData + "/") else { return path == startupData ? "/" : path }
        let short = String(path.dropFirst(startupData.count))
        var a = stat(), b = stat()
        return lstat(path, &a) == 0 && lstat(short, &b) == 0 && a.st_ino == b.st_ino && a.st_dev == b.st_dev ? short : path
    }
}

/// What the app doesn't offer to delete, because macOS or the user's account would break.
public enum Protected {
    /// `nil` if it may go to the Trash, or why not.
    public static func reason(_ path: String, home: String) -> String? {
        let path = Disk.familiar(path)
        if path.hasPrefix(home + "/") {
            let own = String(path.dropFirst(home.count + 1))
            if ["Library", ".Trash", ".ssh", "Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public", "Applications"].contains(own) { return own == ".Trash" ? "Empty the Trash in the Finder instead." : "macOS or your apps need this folder. Open it and choose something inside." }
            if own.hasPrefix(".Trash/") { return "It is in the Trash already. Empty the Trash in the Finder." }
            let library = own.split(separator: "/")
            if library.count == 2, library[0] == "Library", ["Application Support", "Containers", "Group Containers", "Keychains", "Mobile Documents", "CloudStorage", "Preferences", "Mail", "Messages", "Photos", "Accounts"].contains(String(library[1])) { return "Many apps keep their data in it. Open it and choose something inside." }
            if own.hasPrefix("Library/Keychains/") { return "Your passwords are in it." }
            return nil
        }
        let parts = path.split(separator: "/")
        if ["System", "bin", "sbin", "usr", "private", "etc", "var", "tmp", "dev", "cores", "Library"].contains(parts.first.map(String.init) ?? "System"), !path.hasPrefix("/usr/local/") { return "It belongs to macOS or to apps for all users." }
        if parts.count == 1 || (parts.first == "Volumes" && parts.count == 2) { return "It is part of every Mac." }
        if parts.first == "Volumes", [".fseventsd", ".Spotlight-V100", ".Trashes", ".DocumentRevisions-V100", ".TemporaryItems"].contains(String(parts[2])) { return "macOS keeps its own notes about this disk there." }
        if parts.first == "Users", parts.count == 2 { return "It is somebody’s home folder." }
        if home == path || home.hasPrefix(path + "/") { return "Your home folder is in it." }
        return nil
    }
}
