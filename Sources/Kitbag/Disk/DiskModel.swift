import AppKit
import DiskUsage

/// One look at what fills a disk or a folder. It is forgotten when the app quits.
@Observable
final class DiskModel {
    enum Phase: Equatable { case choosing, scanning, ready }

    struct Source: Equatable {
        let name: String
        /// As people know it.
        let path: String
        /// Where the scan starts.
        let scanned: String
        var used: Int64?
    }

    private(set) var phase = Phase.choosing
    private(set) var disks: [Disk] = []
    private(set) var source: Source?
    private(set) var progress = Scan.Progress()
    /// The folder on screen, with what is in it.
    private(set) var open: Folder?
    private(set) var items: [Folder.Item] = []
    private(set) var rings = Rings(nil)
    /// Which color each item of the open folder has. It keeps that when others go.
    private(set) var colors: [String: Int] = [:]
    private(set) var unreadable = 0
    /// What went to the Trash since the scan.
    private(set) var trashed: Int64 = 0
    /// Waits for a yes.
    var deleting: Deletion?
    @ObservationIgnored var show: (Notice) -> Void = { _ in }

    struct Deletion: Identifiable {
        let id = UUID()
        let item: Folder.Item
        let parent: Folder
        let path: String
    }

    @ObservationIgnored private let home: String
    @ObservationIgnored private var top: Folder?
    @ObservationIgnored private var scan: Scan?

    init(home: String) { self.home = home }

    // MARK: Scanning

    func findDisks() {
        Task {
            // A network disk that doesn't answer can take its time.
            let new = await Task.detached { Disk.all() }.value
            if new != disks { disks = new }
        }
    }

    func start(_ disk: Disk) { start(Source(name: disk.name, path: disk.path, scanned: disk.scanned, used: disk.used)) }

    func start(folder: String) {
        // The top of a disk, chosen as a folder.
        if let disk = disks.first(where: { $0.path == folder }) { return start(disk) }
        start(Source(name: (folder as NSString).lastPathComponent, path: folder, scanned: folder))
    }

    func startHome() { start(folder: home) }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.message = "Choose the folder to look at."
        panel.prompt = "Scan"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: open.map(path) ?? home)
        if panel.runModal() == .OK, let path = panel.url?.path { start(folder: path) }
    }

    func scanAgain() {
        guard var source else { return }
        if source.used != nil, let disk = Disk.all().first(where: { $0.path == source.path }) { source.used = disk.used }
        start(source, returningTo: open?.path)
    }

    private func start(_ source: Source, returningTo place: String? = nil) {
        scan?.cancel()
        let scan = Scan(source.scanned, used: source.used)
        (self.scan, self.source, phase, progress, trashed) = (scan, source, .scanning, .init(), 0)
        Task {
            while self.scan === scan {
                progress = scan.progress
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
        Task {
            let result = await Task { try await scan.run(name: source.name) }.result
            guard self.scan === scan else { return }
            self.scan = nil
            switch result {
            case .success(let new?):
                top = new
                unreadable = new.unreadable
                phase = .ready
                enter(Self.find(place ?? "", in: new))
            case .success(nil): close()
            case .failure(let error):
                close()
                show(Notice(title: "Can’t Scan “\(source.name)”", message: error as? Scan.Failure == .notAllowed ? "macOS doesn’t let Kitbag read it. You can allow it in System Settings › Privacy & Security › Full Disk Access." : "It isn’t a folder, or it is gone."))
            }
        }
    }

    /// The same folder as before, or the nearest one that is still there.
    private static func find(_ path: String, in top: Folder) -> Folder {
        path.split(separator: "/").reduce(into: (top, true)) { found, name in
            guard found.1 else { return }
            if let next = found.0.folders.first(where: { $0.name == name }) { found.0 = next } else { found.1 = false }
        }.0
    }

    /// Stops a scan, or goes back to the disks.
    func close() {
        scan?.cancel()
        (scan, top, open, source, items, rings, phase) = (nil, nil, nil, nil, [], Rings(nil), .choosing)
        findDisks()
    }

    // MARK: Moving around

    func enter(_ folder: Folder) {
        guard folder !== open || items.isEmpty else { return }
        open = folder
        colors = [:]
        refresh()
        for (index, item) in items.filter(\.isReal).prefix(RingColors.count).enumerated() { colors[item.id] = index }
    }

    func goUp() { if let parent = open?.parent { enter(parent) } }

    private func refresh() {
        items = open?.items ?? []
        rings = Rings(open)
    }

    // MARK: Files

    func path(_ folder: Folder) -> String {
        guard let source else { return "" }
        let below = folder.path
        return Disk.familiar(below.isEmpty ? source.scanned : source.scanned == "/" ? "/\(below)" : "\(source.scanned)/\(below)")
    }

    func path(_ item: Folder.Item) -> String? {
        guard item.isReal, let open else { return nil }
        if let folder = item.folder { return path(folder) }
        let folder = path(open)
        return folder == "/" ? "/\(item.name)" : "\(folder)/\(item.name)"
    }

    func whyKept(_ item: Folder.Item) -> String? { path(item).flatMap { Protected.reason($0, home: home) } }

    func reveal(_ item: Folder.Item) { if let path = path(item) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } }

    func askToTrash(_ item: Folder.Item) {
        guard let open, let path = path(item) else { return }
        if let reason = whyKept(item) { return show(Notice(title: "Kitbag Doesn’t Delete “\(item.name)”", message: reason)) }
        deleting = Deletion(item: item, parent: open, path: path)
    }

    func trash(_ deletion: Deletion) {
        let isFolder = deletion.item.folder != nil
        var info = stat()
        // It may have become something else since the scan.
        guard lstat(deletion.path, &info) == 0, (info.st_mode & S_IFMT == S_IFDIR) == isFolder else {
            return show(Notice(title: "“\(deletion.item.name)” Has Changed", message: "It was moved, deleted or replaced since the scan. Scan again to see what is there now."))
        }
        Task {
            do {
                try await NSWorkspace.shared.recycle([URL(fileURLWithPath: deletion.path)])
                deletion.parent.remove(deletion.item)
                trashed += deletion.item.size
                // Someone who went into it meanwhile comes back out.
                if let open, let top, open.chain[0] !== top { enter(deletion.parent) } else { refresh() }
            } catch { show(Notice(title: "Can’t Move “\(deletion.item.name)” to the Trash", message: error.localizedDescription)) }
        }
    }

    func openTrash() { NSWorkspace.shared.open(URL(fileURLWithPath: "\(home)/.Trash")) }

    func openPrivacySettings() { URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles").map { _ = NSWorkspace.shared.open($0) } }

    #if DEBUG
    /// For `WindowSnapshot`.
    var summary: String { "\(phase) at:\(open.map(path) ?? "-") \(open?.total.items ?? 0)/\(open?.total.size ?? 0) \(items.prefix(6).map { "\($0.id)=\($0.size)" }) unreadable:\(unreadable) trashed:\(trashed) disks:\(disks.map(\.name)) asking:\(deleting?.path ?? "-") up:\(progress.items)" }
    #endif
}
