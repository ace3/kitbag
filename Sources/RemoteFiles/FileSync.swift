import Darwin
import Foundation

/// Makes one folder like another, in one direction. Nothing happens before the user has seen what would.
public enum FileSync {
    public struct Item: Sendable, Hashable, Identifiable {
        public enum Action: Sendable, Hashable { case add, change, delete }
        public let action: Action
        /// Below the folder, as the source spells it, or the target for something to delete.
        public let path: String
        public let isFolder: Bool
        public let size: UInt64
        public let sourceDate: Date?, targetDate: Date?
        /// Where it goes, or what is deleted.
        let target: String
        /// The target's own version may have work in it that the source hasn't.
        public var isTargetNewer: Bool { if let sourceDate, let targetDate, action == .change { targetDate > sourceDate.addingTimeInterval(1) } else { false } }
        public var id: String { "\(action) \(path)" }
    }

    public struct Preview: Sendable {
        public var items: [Item] = []
        /// Files that are the same already.
        public var same = 0
        /// Neither copied nor deleted, with the reason.
        public var skipped: [(path: String, reason: String)] = []
        /// Folders to make, parents first.
        var folders: [String] = []
        public init() {}
    }

    private struct Side {
        var entries: [String: FileEntry] = [:]
        /// Left alone on both sides, with everything below.
        var blocked: Set<String> = []
        var reasons: [(path: String, reason: String)] = []
    }

    /// `leavingOut` has names with `*` and `?`, such as `*.log`, or paths such as `build/cache`.
    public static func compare(_ from: String, in source: any FilePlace, with to: String, in target: any FilePlace, deleting: Bool, leavingOut: [String]) async throws -> Preview {
        func under(_ path: String, _ parent: String) -> Bool { path == parent || path.hasPrefix(parent.hasSuffix("/") ? parent : parent + "/") }
        if source.id == target.id, under(from, to) || under(to, from) { throw FileError.failed("One folder is inside the other.") }
        guard try await source.entry(from, follow: true)?.kind == .folder else { throw FileError.failed("The folder to copy from isn’t there.") }
        let targetEntry = try await target.entry(to, follow: true)
        guard targetEntry == nil || targetEntry?.kind == .folder else { throw FileError.failed("The target is a file, not a folder.") }
        async let first = scan(from, source, leavingOut)
        async let second = targetEntry == nil ? Side() : scan(to, target, leavingOut)
        let (new, old) = try await (first, second)
        return try plan(new, old, to, for: target, deleting: deleting)
    }

    private static func plan(_ new: Side, _ old: Side, _ to: String, for target: any FilePlace, deleting: Bool) throws -> Preview {
        // An unplugged disk or a mistyped folder in a bucket looks like this.
        if deleting, new.entries.isEmpty, !old.entries.isEmpty { throw FileError.failed("The folder to copy from is empty, so this would delete everything in the other one. Turn off deleting, or delete it there yourself.") }
        // Some places take `Readme` and `README` for one file, so they have to be compared like that.
        func key(_ path: String) -> String { target.ignoresCase ? FileTree.macName(path) : path }
        var there: [String: String] = [:]
        for path in old.entries.keys { there[key(path)] = path }
        let blocked = Set((new.blocked.union(old.blocked)).map(key))
        func isBlocked(_ path: String) -> Bool {
            var path = key(path)
            while true {
                if blocked.contains(path) { return true }
                guard let slash = path.lastIndex(of: "/") else { return false }
                path = String(path[..<slash])
            }
        }
        /// In the target's own spelling, as far as it is there.
        func place(_ path: String) -> String {
            if let known = there[key(path)] { return known }
            guard let slash = path.lastIndex(of: "/") else { return path }
            return place(String(path[..<slash])) + path[slash...]
        }

        var result = Preview(), seen: Set<String> = [], clashes: Set<String> = []
        result.skipped = new.reasons + old.reasons
        for (path, entry) in new.entries.sorted(by: { $0.key < $1.key }) where !isBlocked(path) {
            if clashes.contains(where: { path.hasPrefix($0 + "/") }) { continue }
            guard seen.insert(key(path)).inserted else {
                clashes.insert(path)
                result.skipped.append((path, FileTree.sameName(in: target)))
                continue
            }
            let known = there[key(path)].flatMap { old.entries[$0] }, goal = FilePath.join(to, place(path))
            if let known, known.opensAsFolder != entry.opensAsFolder {
                clashes.insert(path)
                result.skipped.append((path, "It is a file on one side and a folder on the other."))
            } else if entry.kind == .folder {
                if known == nil { result.folders.append(goal) }
            } else if let known {
                let isNewer = if let mine = entry.modified, let its = known.modified { mine > its.addingTimeInterval(1) } else { false }
                // Nobody knows the size of a Google document before it is copied.
                if known.size == entry.size || entry.isExport || known.isExport, !isNewer { result.same += 1; continue }
                result.items.append(Item(action: .change, path: path, isFolder: false, size: entry.size, sourceDate: entry.modified, targetDate: known.modified, target: goal))
            } else {
                result.items.append(Item(action: .add, path: path, isFolder: false, size: entry.size, sourceDate: entry.modified, targetDate: nil, target: goal))
            }
        }
        guard deleting else { return result }

        let wanted = seen.union(clashes.map(key)), clashing = clashes.map(key)
        let extra = old.entries.filter { path, _ in !wanted.contains(key(path)) && !isBlocked(path) && !clashing.contains { key(path).hasPrefix($0 + "/") } }
        // A folder with something in it that stays has to stay too.
        var kept: Set<String> = []
        for path in Array(blocked) + old.entries.keys.filter({ extra[$0] == nil }).map(key) {
            var path = path
            while let slash = path.lastIndex(of: "/") { path = String(path[..<slash]); if !kept.insert(path).inserted { break } }
        }
        var whole: [String] = []
        for (path, entry) in extra.sorted(by: { $0.key < $1.key }) {
            if entry.kind == .folder, kept.contains(key(path)) { continue }
            // The Trash gets a folder as it was, not all its files side by side.
            if target is LocalPlace {
                if let last = whole.last, path.hasPrefix(last + "/") { continue }
                if entry.kind == .folder { whole.append(path) }
            }
            result.items.append(Item(action: .delete, path: path, isFolder: entry.kind == .folder, size: entry.size, sourceDate: nil, targetDate: entry.modified, target: FilePath.join(to, path)))
        }
        return result
    }

    static func isLeftOut(_ path: String, _ patterns: [String]) -> Bool {
        patterns.contains { pattern in
            let pattern = pattern.hasSuffix("/") ? String(pattern.dropLast()) : pattern
            return fnmatch(pattern, pattern.contains("/") ? path : FilePath.name(path), 0) == 0
        }
    }

    private static func scan(_ folder: String, _ place: any FilePlace, _ leavingOut: [String]) async throws -> Side {
        var side = Side()
        func take(_ path: String, _ entry: FileEntry) -> Bool {
            if isLeftOut(path, leavingOut) || FileCopy.isPart(entry.name) { side.blocked.insert(path); return false }
            let reason: String? = switch entry.kind {
            case _ where entry.isUnreadable: "Its name isn’t readable text."
            case .other: "It isn’t a file or a folder."
            case .link where entry.leadsToFolder: "It is a link to a folder."
            default: nil
            }
            if let reason {
                side.blocked.insert(path)
                side.reasons.append((path, reason))
                return false
            }
            side.entries[path] = entry
            return true
        }
        if let all = try await place.tree(folder) {
            for (path, entry) in all.entries.sorted(by: { $0.key < $1.key }) {
                // Below something that is left out.
                var parent = path, isBelow = false
                while let slash = parent.lastIndex(of: "/") { parent = String(parent[..<slash]); if side.blocked.contains(parent) { isBelow = true; break } }
                if !isBelow { _ = take(path, entry) }
            }
            for (path, reason) in all.skipped {
                let below = String(path.dropFirst(folder == "/" ? 1 : folder.count + 1))
                side.blocked.insert(below)
                side.reasons.append((below, reason))
            }
            return side
        }
        try await withThrowingTaskGroup(of: (String, [FileEntry]?).self) { group in
            var waiting = [""], running = 0
            func add() {
                while running < 8, let path = waiting.popLast() {
                    running += 1
                    group.addTask {
                        try Task.checkCancellation()
                        // Not being allowed to look into the folder itself is no reason to go on.
                        do { return (path, try await place.list(path.isEmpty ? folder : FilePath.join(folder, path))) } catch FileError.denied where !path.isEmpty { return (path, nil) }
                    }
                }
            }
            add()
            while let (path, entries) = try await group.next() {
                running -= 1
                if let entries {
                    for var entry in entries {
                        let below = path.isEmpty ? entry.name : "\(path)/\(entry.name)"
                        if entry.kind == .link, !entry.leadsToFolder, !entry.isUnreadable, !isLeftOut(below, leavingOut) {
                            // Copied as the file it leads to.
                            guard let real = try await place.entry(FilePath.join(folder, below), follow: true), real.kind == .file else {
                                side.blocked.insert(below)
                                side.reasons.append((below, "It is a link that leads nowhere."))
                                continue
                            }
                            (entry.kind, entry.size, entry.modified) = (.file, real.size, real.modified)
                        }
                        if take(below, entry), entry.kind == .folder { waiting.append(below) }
                    }
                } else {
                    side.entries[path] = nil
                    side.blocked.insert(path)
                    side.reasons.append((path, "You have no permission to open it."))
                }
                add()
            }
        }
        return side
    }

    /// The copy that does it. `chosen` are the items of the preview that the user left on.
    public static func copy(_ preview: Preview, _ chosen: [Item], from: String, to: String) -> TreeCopy {
        var plan = FileTree.Plan()
        plan.folders = [to] + preview.folders
        plan.files = chosen.filter { $0.action != .delete }.map { FileTree.File(from: FilePath.join(from, $0.path), to: $0.target, size: $0.size) }
        // The deepest first, so a folder is empty when its turn comes.
        let removals = chosen.filter { $0.action == .delete }.sorted { $0.path > $1.path }
        return TreeCopy(from: from, to: to, plan: plan, replacing: Set(chosen.filter { $0.action == .change }.map(\.target)), removals: removals)
    }
}
