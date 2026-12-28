import Foundation
import RemoteFiles
import SSHRuntime

/// Something other than a copy that is being done to files, such as deleting them.
@Observable
final class FileJob: Identifiable {
    let id = UUID()
    /// Such as “Deleting 3 items”.
    let title: String, symbol: String
    let spot: FileSpot, folder: String
    /// What it changes in that folder.
    let names: Set<String>
    let canStop: Bool
    let start = Date.now
    /// Not at once, so what takes no time doesn't make the list jump.
    var isShown = false
    var isStopping = false
    /// The work is done and the folder is being read again.
    var isUpdating = false
    /// How many of `names` are done.
    var done = 0
    /// Files and folders that are gone, also those inside of others.
    var removed = 0
    @ObservationIgnored var task: Task<Void, Never>?

    init(_ title: String, symbol: String, on spot: FileSpot, in folder: String, names: Set<String>, canStop: Bool = false) {
        (self.title, self.symbol, self.spot, self.folder, self.names, self.canStop) = (title, symbol, spot, folder, names, canStop)
    }
}

/// One line of the transfer list: a file or folder on its way.
@Observable
final class FileTransfer: Identifiable {
    enum State: Equatable { case waiting, preparing, asking, running, paused, failed(String), done, canceled }

    let id = UUID()
    let source: FileSpot, target: FileSpot
    let copy: TreeCopy
    var state = State.waiting
    /// `nil` until it is known whether files are in the way.
    @ObservationIgnored var replaces: Bool?
    @ObservationIgnored var task: Task<Void, Never>?
    var problems: [(path: String, reason: String)] = []
    /// Files that were there already and stay as they are.
    var skipped = 0
    private(set) var bytes: UInt64 = 0
    private(set) var size: UInt64 = 0
    private(set) var filesDone = 0
    private(set) var files = 0
    /// Bytes per second.
    private(set) var speed = 0.0
    @ObservationIgnored private var last: (time: ContinuousClock.Instant, bytes: UInt64)?

    /// Makes the target like the source, as the user agreed to in a preview.
    let isSync: Bool
    /// Files a sync deleted.
    var removed = 0

    init(_ source: FileSpot, _ from: String, _ target: FileSpot, _ to: String) {
        (self.source, self.target, copy, isSync) = (source, target, TreeCopy(from: from, to: to), false)
    }

    init(syncing copy: TreeCopy, _ source: FileSpot, _ target: FileSpot) {
        (self.source, self.target, self.copy, isSync, replaces) = (source, target, copy, true, true)
    }

    var name: String { FilePath.name(copy.from) }
    var isRunning: Bool { state == .preparing || state == .running }
    var isActive: Bool { isRunning || state == .waiting }
    var isOver: Bool { state == .done || state == .canceled }
    var canResume: Bool { if case .failed = state { true } else { state == .paused } }

    /// Takes over what the copy counted.
    func look() {
        let now = copy.progress.now, time = ContinuousClock.now
        if let last, state == .running {
            let seconds = last.time.duration(to: time) / .seconds(1), new = Double(now.bytes &- min(last.bytes, now.bytes)) / max(seconds, 0.001)
            speed = speed == 0 ? new : speed * 0.8 + new * 0.2
        } else { speed = 0 }
        last = state == .running ? (time, now.bytes) : nil
        (bytes, size, filesDone, files) = now
    }
}

/// A server's file that is open in an editor on this Mac.
@Observable
final class FileEdit: Identifiable {
    enum State: Equatable { case opening, open, sending, asking, kept, sentAt(Date), failed(String) }

    /// Enough to notice that the file was saved.
    struct Version: Equatable { let size: Int, time: Date, number: Int }

    let id = UUID()
    let spot: FileSpot, path: String, folder: String, file: String
    var state = State.opening
    /// The server's file as this app last saw it.
    @ObservationIgnored var known: FileEntry?
    @ObservationIgnored var sent: Version?
    @ObservationIgnored private var watcher: FolderWatcher?

    init(_ spot: FileSpot, _ path: String, folder: String) {
        (self.spot, self.path, self.folder, file) = (spot, path, folder, FilePath.join(folder, FilePath.name(path)))
    }

    var name: String { FilePath.name(path) }
    var saved: Version? {
        guard let info = try? FileManager.default.attributesOfItem(atPath: file) else { return nil }
        return Version(size: info[.size] as? Int ?? 0, time: info[.modificationDate] as? Date ?? .distantPast, number: info[.systemFileNumber] as? Int ?? 0)
    }
    /// While an editor replaces the file, there is none for a moment.
    var hasUnsent: Bool { state != .opening && saved != nil && saved != sent }

    func watch(_ changed: @escaping @MainActor @Sendable () -> Void) { watcher = FolderWatcher([folder]) { Task { @MainActor in changed() } } }
    func stopWatching() { watcher = nil }
}
