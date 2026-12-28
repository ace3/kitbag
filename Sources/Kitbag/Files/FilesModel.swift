import AppKit
import RemoteFiles

/// An S3 bucket, or all buckets of an account, as the user set it up.
struct Bucket: Hashable, Codable, Identifiable {
    var id = UUID()
    var name = ""
    var account = S3Account()
    /// The vault's secret with the access key. `nil` signs in with a profile of the aws command.
    var secret: UUID?
}

/// What a pane can show.
enum FileSpot: Hashable {
    case mac
    case server(String)
    case bucket(Bucket)
    case drive(CloudDrive)

    var title: String { switch self { case .mac: "This Mac"; case .server(let alias): alias; case .bucket(let bucket): bucket.name; case .drive(let drive): drive.name } }
    var symbol: String { switch self { case .mac: "laptopcomputer"; case .server: "server.rack"; case .bucket: "shippingbox"; case .drive: "cloud" } }
    var bucket: Bucket? { if case .bucket(let bucket) = self { bucket } else { nil } }
    var drive: CloudDrive? { if case .drive(let drive) = self { drive } else { nil } }
    /// Buckets and drives have no home folder and no permissions.
    var isFileSystem: Bool { bucket == nil && drive == nil }
    /// What becomes of files that are deleted there.
    var afterDeleting: String {
        switch self {
        case .mac: "They go to the Trash."
        case .server: "A server has no Trash, so this can’t be undone."
        case .bucket: "This can’t be undone, unless the bucket keeps old versions."
        case .drive(let drive): drive.kind == .google ? "They go to the trash of Google Drive, which keeps them for 30 days." : "On its website you can restore them for 30 days or longer, depending on your plan."
        }
    }
    /// For links that are dragged between the panes.
    fileprivate var key: String { switch self { case .mac: "mac"; case .server(let alias): "server \(alias)"; case .bucket(let bucket): "bucket \(bucket.id)"; case .drive(let drive): "drive \(drive.name)" } }
}

/// One side of the Files page.
@Observable
final class FilePane {
    fileprivate(set) var spot: FileSpot?
    fileprivate(set) var path = ""
    fileprivate(set) var entries: [FileEntry] = [] { didSet { arrange() } }
    /// Sorted, folders first, without the hidden ones.
    private(set) var shown: [FileEntry] = []
    var selection: Set<String> = []
    fileprivate(set) var isLoading = false
    /// Why nothing can be shown.
    fileprivate(set) var problem: String?
    var showsHidden = false { didSet { arrange() } }
    var order = [KeyPathComparator(\FileEntry.name, comparator: .localizedStandard)] { didSet { arrange() } }
    /// The folders shown before this one, and those that Back left.
    fileprivate(set) var back: [String] = []
    fileprivate(set) var forward: [String] = []
    @ObservationIgnored fileprivate var loading: Task<Void, Never>?

    /// The first row of every folder that is in another one. It leads there and is never copied or deleted.
    static let up = FileEntry(name: "..", kind: .folder)
    var canGoUp: Bool { isOpen && path != "/" }

    var selected: [FileEntry] { shown.filter { selection.contains($0.name) } }
    /// Ready to take files.
    var isOpen: Bool { spot != nil && problem == nil && !path.isEmpty }

    private func arrange() {
        let visible = entries.filter { showsHidden || !$0.name.hasPrefix(".") }.sorted(using: order)
        shown = visible.filter(\.opensAsFolder) + visible.filter { !$0.opensAsFolder }
        selection.formIntersection(shown.map(\.name))
    }
}

extension FileEntry {
    var time: Date { modified ?? .distantPast }
    var modeText: String { permissions ?? "" }
}

@Observable
final class FilesModel {
    /// Something the user has to agree to first.
    enum Question: Identifiable {
        case delete(FileSpot, folder: String, [FileEntry])
        case replace(FileTransfer, [String])
        case overwrite(FileEdit)

        var id: String {
            switch self {
            case .delete(let spot, let folder, let entries): "delete \(spot.key) \(folder) \(entries.map(\.name))"
            case .replace(let transfer, _): "replace \(transfer.id)"
            case .overwrite(let edit): "overwrite \(edit.id)"
            }
        }
    }

    /// The file whose permissions are being changed.
    struct Permissions: Identifiable {
        let id = UUID()
        let pane: FilePane, spot: FileSpot, path: String, entry: FileEntry
    }

    let left = FilePane(), right = FilePane()
    /// The side that was used last, for the menu.
    @ObservationIgnored var usedRight = false
    var active: FilePane { usedRight ? right : left }
    private(set) var transfers: [FileTransfer] = []
    private(set) var jobs: [FileJob] = []
    private(set) var edits: [FileEdit] = []
    private(set) var questions: [Question] = []
    var permissions: Permissions?
    /// Two folders that are being compared.
    var sync: FolderSync?
    /// The bucket that is being set up or changed.
    var bucketDraft: Bucket?
    private(set) var buckets: [Bucket] = (UserDefaults.standard.data(forKey: SettingKey.buckets)).flatMap { try? JSONDecoder().decode([Bucket].self, from: $0) } ?? [] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(buckets), forKey: SettingKey.buckets) }
    }

    /// Signing in to a new cloud drive, or again to one, or changing it.
    struct DriveSetup: Identifiable { let id = UUID(); var drive: CloudDrive?, isEditing = false }
    var driveSetup: DriveSetup?
    /// As rclone has them in its settings.
    private(set) var drives: [CloudDrive] = []
    /// Whether rclone has answered.
    private(set) var knowsDrives = false
    /// Why rclone's drives can't be shown.
    private(set) var driveProblem: String?
    /// Counts up when a drive has a new sign-in or client ID.
    private(set) var driveChanges = 0
    @ObservationIgnored var findDrives: () async throws -> [CloudDrive] = { [] }

    /// Asks for approval where a key wants it.
    @ObservationIgnored var connect: (FileSpot) async throws -> any FilePlace = { _ in throw FileError.failed("Kitbag is quitting.") }
    @ObservationIgnored var show: (Notice) -> Void = { _ in }
    @ObservationIgnored let mac: LocalPlace
    @ObservationIgnored private let home: String

    init(home: String) { (self.home, mac) = (home, LocalPlace(home: home)) }

    // MARK: Connections

    private final class Connection {
        let task: Task<any FilePlace, Error>
        var lastUse = ContinuousClock.now
        init(_ task: Task<any FilePlace, Error>) { self.task = task }
    }
    /// One for each server, bucket or drive, however many use it.
    @ObservationIgnored private var connections: [FileSpot: Connection] = [:]
    @ObservationIgnored private var cleaner: Task<Void, Never>?
    /// So a key that was approved once isn't usable all day.
    static let idleTime = Duration.seconds(15 * 60)

    func place(_ spot: FileSpot) async throws -> any FilePlace {
        guard spot != .mac else { return mac }
        if let connection = connections[spot] {
            connection.lastUse = .now
            return try await connection.task.value
        }
        let connection = Connection(Task { try await connect(spot) })
        connections[spot] = connection
        do {
            let place = try await connection.task.value
            (place as? SFTPPlace)?.whenEnded { [weak self, weak connection] _ in
                Task { @MainActor in if let self, let connection, self.connections[spot] === connection { self.connections[spot] = nil } }
            }
            startCleaner()
            return place
        } catch {
            if connections[spot] === connection { connections[spot] = nil }
            throw error
        }
    }

    private func startCleaner() {
        guard cleaner == nil else { return }
        cleaner = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard let self, !connections.isEmpty else { break }
                closeUnused()
            }
            self?.cleaner = nil
        }
    }

    /// Closes what nothing shows or copies, and what wasn't used for a while.
    private func closeUnused() {
        let shown = [left, right].compactMap(\.spot)
        for (spot, connection) in connections {
            if sync?.isComparing == true || jobs.contains(where: { $0.spot == spot }) || transfers.contains(where: { $0.isActive && ($0.source == spot || $0.target == spot) }) || edits.contains(where: { $0.spot == spot && $0.state == .sending }) {
                connection.lastUse = .now
            } else if !shown.contains(spot) || connection.lastUse.duration(to: .now) > Self.idleTime {
                close(spot)
            }
        }
    }

    private func close(_ spot: FileSpot) {
        guard let connection = connections.removeValue(forKey: spot) else { return }
        connection.task.cancel()
        Task { await (try? connection.task.value as? SFTPPlace)?.disconnect() }
    }

    /// Forgets the access keys that came from the vault. A copy that is running ends with the one it has.
    func closeBuckets() { for spot in connections.keys where spot.bucket?.secret != nil { close(spot) } }

    // MARK: Buckets

    /// Adds it or changes the one with its id.
    func save(_ bucket: Bucket, opens: Bool = true) {
        let old = buckets.first { $0.id == bucket.id }
        if let old { buckets = buckets.map { $0.id == bucket.id ? bucket : $0 }; close(.bucket(old)) } else { buckets.append(bucket) }
        buckets.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let showing = [left, right].filter { $0.spot?.bucket?.id == bucket.id }
        for pane in showing { open(.bucket(bucket), in: pane) }
        if old == nil, opens { open(.bucket(bucket), in: left.spot == nil || left.spot == .mac ? right : left) }
    }

    /// Only from this app. The bucket and its key in the vault stay.
    func forget(_ bucket: Bucket) {
        buckets.removeAll { $0.id == bucket.id }
        for pane in [left, right] where pane.spot?.bucket?.id == bucket.id { open(.mac, in: pane) }
        close(.bucket(bucket))
    }

    /// Anyone who has the link can download the file until it runs out.
    func copyLink(_ entry: FileEntry, in pane: FilePane, for time: Duration) {
        guard let spot = pane.spot else { return }
        let path = FilePath.join(pane.path, entry.name)
        run(FileJob("Making a link to “\(entry.name)”", symbol: "link", on: spot, in: pane.path, names: [entry.name]), or: "Can’t Make a Link", changes: false) { [self] place, _ in
            guard let link = try await (place as? S3Place)?.link(path, for: time) else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(link, forType: .string)
            let end = Date.now.addingTimeInterval(time / .seconds(1))
            show(Notice(title: "Link Copied", message: "Anyone who has it can download “\(entry.name)” until \(end.formatted(date: .abbreviated, time: .shortened)). It ends sooner if the profile’s sign-in does."))
        }
    }

    // MARK: Cloud drives

    /// Without rclone, or when it can't open its settings, there are none.
    func loadDrives() async {
        defer { knowsDrives = true }
        do {
            let new = try await findDrives()
            driveProblem = nil
            if new != drives { drives = new }
        } catch { if !(error is CancellationError) { driveProblem = FileError.explain(error) } }
    }

    func signedIn(to drive: CloudDrive, opens: Bool) async {
        await loadDrives()
        driveSetup = nil
        driveChanges += 1
        close(.drive(drive))
        let showing = [left, right].filter { $0.spot == .drive(drive) }
        for pane in showing { open(.drive(drive), in: pane) }
        if showing.isEmpty, opens { open(.drive(drive), in: left.spot == nil || left.spot == .mac ? right : left) }
    }

    func rename(_ drive: CloudDrive, to name: String, with tool: Rclone) async throws {
        try checkUnused(drive)
        try await tool.rename(drive, to: name)
        await changed(drive, to: CloudDrive(name: name, kind: drive.kind))
    }

    func remove(_ drive: CloudDrive, with tool: Rclone) async throws {
        try checkUnused(drive)
        try await tool.remove(drive)
        await changed(drive, to: nil)
    }

    /// A copy that goes on later would look for the old name.
    private func checkUnused(_ drive: CloudDrive) throws {
        let spot = FileSpot.drive(drive)
        guard !transfers.contains(where: { !$0.isOver && ($0.source == spot || $0.target == spot) }), !edits.contains(where: { $0.spot == spot }), !jobs.contains(where: { $0.spot == spot }) else {
            throw FileError.failed("Files of this drive are still being copied, changed or edited. Finish or cancel that on the Files page first.")
        }
    }

    private func changed(_ old: CloudDrive, to new: CloudDrive?) async {
        await loadDrives()
        close(.drive(old))
        for pane in [left, right] where pane.spot == .drive(old) {
            if let new {
                pane.spot = .drive(new)
                reload(pane)
            } else { open(.mac, in: pane) }
        }
    }

    // MARK: Looking around

    func other(_ pane: FilePane) -> FilePane { pane === left ? right : left }

    /// Shows this Mac on the left the first time.
    func start() {
        if left.spot == nil { open(.mac, in: left) }
        Task { await loadDrives() }
    }

    func open(_ spot: FileSpot, in pane: FilePane) {
        pane.loading?.cancel()
        (pane.spot, pane.path, pane.entries, pane.selection, pane.problem) = (spot, "", [], [], nil)
        (pane.back, pane.forward) = ([], [])
        go(to: nil, in: pane)
        closeUnused()
    }

    func reload(_ pane: FilePane) { go(to: pane.path.isEmpty ? nil : pane.path, in: pane) }
    func goUp(_ pane: FilePane) { if pane.canGoUp { go(to: FilePath.parent(pane.path), in: pane, selecting: FilePath.name(pane.path)) } }
    func goBack(_ pane: FilePane) { if let last = pane.back.last { go(to: last, in: pane, selecting: Self.step(from: pane.path, to: last), as: .back) } }
    func goForward(_ pane: FilePane) { if let last = pane.forward.last { go(to: last, in: pane, as: .forward) } }

    private enum Move { case new, back, forward }
    /// The folder on the way down again, to find it in the list.
    private static func step(from path: String, to folder: String) -> String? {
        let start = folder == "/" ? "/" : folder + "/"
        return path.hasPrefix(start) ? path.dropFirst(start.count).split(separator: "/").first.map(String.init) : nil
    }

    /// `nil` is the home folder.
    func go(to folder: String?, in pane: FilePane, selecting name: String? = nil) { go(to: folder, in: pane, selecting: name, as: .new) }

    private func go(to folder: String?, in pane: FilePane, selecting name: String? = nil, as move: Move) {
        guard let spot = pane.spot else { return }
        usedRight = pane === right
        pane.loading?.cancel()
        pane.isLoading = true
        pane.loading = Task {
            do {
                let place = try await place(spot)
                var path = folder ?? ""
                if folder == nil { path = try await place.home() }
                if path == "~" || path.hasPrefix("~/") { path = FilePath.join(try await place.home(), String(path.dropFirst(2))) }
                if !path.hasPrefix("/") { path = FilePath.join(pane.path, path) }
                while path.count > 1, path.hasSuffix("/") { path.removeLast() }
                let entries = try await place.list(path)
                guard !Task.isCancelled else { return }
                let isSame = pane.path == path
                if !isSame, !pane.path.isEmpty {
                    switch move {
                    case .new: (pane.back, pane.forward) = (pane.back + [pane.path], [])
                    case .back: pane.back.removeLast(); pane.forward.append(pane.path)
                    case .forward: pane.forward.removeLast(); pane.back.append(pane.path)
                    }
                }
                (pane.path, pane.problem) = (path, nil)
                if !isSame { pane.selection = [] }
                pane.entries = entries
                if let name, pane.shown.contains(where: { $0.name == name }) { pane.selection = [name] }
            } catch {
                guard !Task.isCancelled else { return }
                // A folder that can't be opened is no reason to lose the one that is shown.
                // A drive has no connection that could be gone.
                if case .disconnected? = error as? FileError, spot.drive == nil { pane.problem = Self.explain(error, spot) } else if pane.path.isEmpty { pane.problem = Self.explain(error, spot) } else {
                    show(Notice(title: "Can’t Open “\(FilePath.name(folder ?? "the home folder"))”", message: Self.explain(error, spot)))
                }
            }
            pane.isLoading = false
        }
    }

    static func explain(_ error: Error, _ spot: FileSpot) -> String {
        let text = FileError.explain(error)
        // Known hosts and passwords need questions that only a terminal can ask.
        if text.contains("Host key verification failed") { return "ssh doesn’t know this server yet, or its key changed. Connect to it once in a terminal, then try again.\n\n\(text)" }
        if text.contains("Permission denied (") { return "The server didn’t accept your keys. Files can’t ask for a password.\n\n\(text)" }
        return text
    }

    func openEntry(_ entry: FileEntry, in pane: FilePane) {
        guard !entry.isUnreadable else { return show(Notice(title: "Can’t Open It", message: "Its name isn’t readable text.")) }
        let path = FilePath.join(pane.path, entry.name)
        if entry.opensAsFolder { return go(to: path, in: pane) }
        if pane.spot == .mac { NSWorkspace.shared.open(URL(fileURLWithPath: path)) } else { edit(entry, in: pane) }
    }

    /// Shows the folder again in the panes that are looking at it.
    func refresh(_ folder: String, on spot: FileSpot) { for pane in [left, right] where pane.spot == spot && pane.path == folder { reload(pane) } }

    // MARK: Changing

    /// Shows that something is going on until it is done and the folder is up to date. `problem` is the title if it fails.
    private func run(_ job: FileJob, or problem: String, changes: Bool = true, _ body: @escaping (any FilePlace, FileJob) async throws -> Void) {
        jobs.append(job)
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            job.isShown = true
        }
        job.task = Task {
            do { try await body(place(job.spot), job) } catch { if !job.isStopping { show(Notice(title: problem, message: Self.explain(error, job.spot))) } }
            if changes {
                job.isUpdating = true
                refresh(job.folder, on: job.spot)
                for pane in [left, right] where pane.spot == job.spot && pane.path == job.folder { await pane.loading?.value }
            }
            jobs.removeAll { $0 === job }
        }
    }

    /// What is being done to this file or folder now.
    func job(for entry: FileEntry, in pane: FilePane) -> FileJob? { jobs.first { $0.spot == pane.spot && $0.folder == pane.path && $0.names.contains(entry.name) } }
    func isBusy(_ pane: FilePane) -> Bool { pane.isLoading || jobs.contains { $0.spot == pane.spot && $0.folder == pane.path } }

    /// What is deleted by then stays deleted.
    func stop(_ job: FileJob) {
        job.isStopping = true
        job.task?.cancel()
    }

    private func change(_ pane: FilePane, _ title: String, _ symbol: String, names: Set<String>, or problem: String, _ body: @escaping (any FilePlace) async throws -> Void) {
        guard let spot = pane.spot else { return }
        run(FileJob(title, symbol: symbol, on: spot, in: pane.path, names: names), or: problem) { place, _ in try await body(place) }
    }

    func makeFolder(_ name: String, in pane: FilePane) {
        guard FilePath.isSafe(name) else { return show(Notice(title: "Can’t Make “\(name)”", message: "A name can’t be empty or contain a slash.")) }
        let path = FilePath.join(pane.path, name)
        change(pane, "Making “\(name)”", "folder.badge.plus", names: [name], or: "Can’t Make “\(name)”") { place in
            guard try await place.entry(path, follow: false) == nil else { throw FileError.exists }
            try await place.makeFolder(path)
        }
    }

    func rename(_ entry: FileEntry, to name: String, in pane: FilePane) {
        guard name != entry.name, job(for: entry, in: pane) == nil else { return }
        guard FilePath.isSafe(name) else { return show(Notice(title: "Can’t Rename “\(entry.name)”", message: "A name can’t be empty or contain a slash.")) }
        let folder = pane.path
        change(pane, "Renaming “\(entry.name)” to “\(name)”", "pencil", names: [entry.name], or: "Can’t Rename “\(entry.name)”") { try await $0.move(FilePath.join(folder, entry.name), to: FilePath.join(folder, name), replacing: false) }
    }

    func setPermissions(_ target: Permissions, mode: UInt16, owner: UInt32?, group: UInt32?) {
        change(target.pane, "Changing the permissions of “\(target.entry.name)”", "lock", names: [target.entry.name], or: "Can’t Change “\(target.entry.name)”") { place in
            // First, because changing the owner takes some permissions away.
            if let owner, let group, (owner, group) != (target.entry.owner, target.entry.group) { try await place.setOwner(target.path, owner: owner, group: group) }
            if mode != target.entry.mode { try await place.setMode(target.path, mode) }
        }
    }

    /// The Mac has a Trash. Elsewhere it asks first.
    func delete(_ entries: [FileEntry], in pane: FilePane) {
        let entries = entries.filter { job(for: $0, in: pane) == nil }
        guard !entries.isEmpty, let spot = pane.spot else { return }
        if let bad = entries.first(where: \.isUnreadable) { return show(Notice(title: "Can’t Delete “\(bad.name)”", message: "Its name isn’t readable text. Delete it in a terminal.")) }
        guard spot != .mac else {
            let folder = pane.path
            return run(FileJob("Moving \(Self.name(entries)) to the Trash", symbol: "trash", on: .mac, in: folder, names: Set(entries.map(\.name))), or: "Can’t Move It to the Trash") { _, _ in
                do { try await NSWorkspace.shared.recycle(entries.map { URL(fileURLWithPath: FilePath.join(folder, $0.name)) }) } catch { throw FileError.failed(error.localizedDescription) }
            }
        }
        ask(.delete(spot, folder: pane.path, entries))
    }

    private static func name(_ entries: [FileEntry]) -> String { entries.count == 1 ? "“\(entries[0].name)”" : "\(entries.count) items" }

    private func ask(_ question: Question) { questions.append(question) }

    /// `yes` is deleting or replacing. For files that are there already, `false` skips them and `nil` stops the copy.
    func answer(_ question: Question, _ yes: Bool?) {
        guard questions.contains(where: { $0.id == question.id }) else { return }
        questions.removeAll { $0.id == question.id }
        switch question {
        case .delete(let spot, let folder, let entries):
            guard yes == true else { return }
            run(FileJob("Deleting \(Self.name(entries))", symbol: "trash", on: spot, in: folder, names: Set(entries.map(\.name)), canStop: true), or: "Not Everything Was Deleted") { place, job in
                for entry in entries {
                    try await FileTree.delete(FilePath.join(folder, entry.name), in: place) { Task { @MainActor in job.removed += 1 } }
                    job.done += 1
                }
            }
        case .replace(let transfer, _):
            guard let yes else { return cancel(transfer) }
            transfer.replaces = yes
            transfer.state = .waiting
            pump()
        case .overwrite(let edit):
            if yes == true { send(edit, overwriting: true) } else { edit.state = .kept }
        }
    }

    // MARK: Copying

    /// Copies what is selected in one pane into the folder of the other.
    func copySelection(from pane: FilePane) { copy(pane.selected, from: pane, to: other(pane)) }

    func copy(_ entries: [FileEntry], from pane: FilePane, to other: FilePane) {
        guard let source = pane.spot, let target = other.spot, other.isOpen else { return }
        if entries.contains(where: \.isUnreadable) { show(Notice(title: "Some Names Can’t Be Used", message: "Files whose names aren’t readable text were left out.")) }
        add(entries.filter { !$0.isUnreadable }.map { FileTransfer(source, FilePath.join(pane.path, $0.name), target, FilePath.join(other.path, $0.name)) })
    }

    /// Files dragged here from the other pane, or from the Finder.
    func drop(_ urls: [URL], on pane: FilePane) -> Bool {
        guard let target = pane.spot, pane.isOpen else { return false }
        let other = other(pane)
        let new = urls.compactMap { url -> FileTransfer? in
            var spot = FileSpot.mac, path = url.path
            if !url.isFileURL {
                // Any web page can offer such a link, so only what the other pane shows counts.
                guard let (key, file) = FileLink.read(url), let its = other.spot, its != .mac, its.key == key, FilePath.parent(file) == other.path, other.entries.contains(where: { $0.name == FilePath.name(file) && !$0.isUnreadable }) else { return nil }
                (spot, path) = (its, file)
            }
            let to = FilePath.join(pane.path, FilePath.name(path))
            return spot == target && to == path ? nil : FileTransfer(spot, path, target, to)
        }
        add(new)
        return !new.isEmpty
    }

    private func add(_ new: [FileTransfer]) {
        // Two copies to one place would get in each other's way.
        transfers += new.filter { new in !transfers.contains { !$0.isOver && $0.target == new.target && $0.copy.to == new.copy.to } }
        pump()
    }

    /// A few at a time.
    private func pump() {
        while transfers.count(where: \.isRunning) < 2, let next = transfers.first(where: { $0.state == .waiting }) { run(next) }
    }

    private func run(_ transfer: FileTransfer) {
        transfer.state = transfer.replaces == nil ? .preparing : .running
        let old = transfer.task
        transfer.task = Task {
            // After a pause: two runs must not write the same file.
            await old?.value
            let watch = Task { while !Task.isCancelled { transfer.look(); try? await Task.sleep(for: .milliseconds(250)) } }
            defer { watch.cancel() }
            do {
                let places = (source: try await place(transfer.source), target: try await place(transfer.target))
                if transfer.replaces == nil {
                    let there = try await transfer.copy.prepare(places)
                    try Task.checkCancellation()
                    if !there.isEmpty {
                        transfer.state = .asking
                        ask(.replace(transfer, there))
                        return pump()
                    }
                    transfer.replaces = false
                }
                transfer.state = .running
                try await transfer.copy.run(places, replacing: transfer.replaces == true)
                (transfer.problems, transfer.skipped, transfer.removed) = await (transfer.copy.problems, transfer.copy.skipped, transfer.copy.removed)
                transfer.state = .done
            } catch {
                // Pausing and canceling set the state themselves.
                if transfer.isRunning { transfer.state = .failed(Self.explain(error, transfer.source == .mac ? transfer.target : transfer.source)) }
            }
            transfer.look()
            refresh(FilePath.parent(transfer.copy.to), on: transfer.target)
            if transfer.isSync { refresh(transfer.copy.to, on: transfer.target) }
            pump()
        }
    }

    // MARK: Syncing

    /// From this pane's folder to the other's.
    func startSync(from pane: FilePane) {
        guard let source = pane.spot, let target = other(pane).spot, pane.isOpen, other(pane).isOpen else { return }
        sync = FolderSync(.init(spot: source, path: pane.path), .init(spot: target, path: other(pane).path))
    }

    func compare(_ sync: FolderSync) {
        guard !sync.isComparing else { return }
        sync.keepLeavesOut()
        let (from, to, deletes, patterns) = (sync.from, sync.to, sync.deletes, sync.patterns)
        (sync.preview, sync.problem, sync.isComparing) = (nil, nil, true)
        sync.task = Task {
            do {
                let source = try await place(from.spot), target = try await place(to.spot)
                let preview = try await FileSync.compare(from.path, in: source, with: to.path, in: target, deleting: deletes, leavingOut: patterns)
                guard !Task.isCancelled else { return }
                sync.take(preview)
            } catch {
                guard !Task.isCancelled else { return }
                sync.problem = Self.explain(error, from.spot == .mac ? to.spot : from.spot)
            }
            sync.isComparing = false
        }
    }

    /// Does what the preview shows, as far as it is checked.
    func run(_ sync: FolderSync) {
        guard let preview = sync.preview, !sync.chosen.isEmpty else { return }
        guard !transfers.contains(where: { !$0.isOver && $0.target == sync.to.spot && $0.copy.to == sync.to.path }) else {
            sync.problem = "Another copy into this folder isn’t finished."
            return
        }
        let copy = FileSync.copy(preview, sync.chosen, from: sync.from.path, to: sync.to.path)
        add([FileTransfer(syncing: copy, sync.from.spot, sync.to.spot)])
        self.sync = nil
    }

    func pause(_ transfer: FileTransfer) {
        guard transfer.isRunning || transfer.state == .waiting else { return }
        transfer.state = .paused
        transfer.task?.cancel()
        pump()
    }

    /// Goes on after a pause or a problem.
    func resume(_ transfer: FileTransfer) {
        guard transfer.canResume else { return }
        transfer.state = .waiting
        pump()
    }

    /// Stops it and removes the parts. Files that are complete stay.
    func cancel(_ transfer: FileTransfer) {
        questions.removeAll { if case .replace(let other, _) = $0 { other.id == transfer.id } else { false } }
        transfer.state = .canceled
        transfer.task?.cancel()
        Task {
            await transfer.task?.value
            if transfer.copy.progress.now.bytes > 0, let source = try? await place(transfer.source), let target = try? await place(transfer.target) {
                await transfer.copy.discard((source, target))
                refresh(FilePath.parent(transfer.copy.to), on: transfer.target)
            }
            transfers.removeAll { $0.id == transfer.id }
            pump()
        }
    }

    func clearFinished() { transfers.removeAll { $0.state == .done } }

    // MARK: Editing

    /// Larger ones are no text.
    static let editLimit: UInt64 = 50_000_000
    @ObservationIgnored private lazy var editFolder: String = {
        let folder = "\(home)/Library/Application Support/Kitbag/Editing"
        // From a time the app didn't quit properly. They may have changes that never arrived.
        let old = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).map { URL(fileURLWithPath: "\(folder)/\($0)") }
        for url in old { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) }
        return folder
    }()

    /// Opens a copy in the user's editor. Each time it is saved there, it goes back to the server.
    func edit(_ entry: FileEntry, in pane: FilePane) {
        guard let spot = pane.spot, spot != .mac else { return }
        let path = FilePath.join(pane.path, entry.name)
        if let open = edits.first(where: { $0.spot == spot && $0.path == path }) { return openEditor(open) }
        guard !entry.isExport else { return show(Notice(title: "Can’t Edit “\(entry.name)” Here", message: "It is a Google document. Open it in Google Drive, or copy it to this Mac as an Office file.")) }
        guard entry.size <= Self.editLimit else { return show(Notice(title: "“\(entry.name)” Is Too Large to Edit", message: "Copy it to this Mac instead.")) }
        let edit = FileEdit(spot, path, folder: "\(editFolder)/\(UUID().uuidString.prefix(8))")
        edits.append(edit)
        Task {
            do {
                try FileManager.default.createDirectory(atPath: edit.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let place = try await place(spot)
                try await FileCopy(from: path, in: place, to: edit.file, in: mac).run(replacing: false)
                edit.known = try await place.entry(path, follow: true)
                edit.sent = edit.saved
                edit.state = .open
                edit.watch { [weak self, weak edit] in if let self, let edit { self.check(edit) } }
                openEditor(edit)
            } catch {
                drop(edit)
                show(Notice(title: "Can’t Open “\(entry.name)”", message: Self.explain(error, spot)))
            }
        }
    }

    /// Always an editor. The app for the file's type could run what a server sent.
    private func openEditor(_ edit: FileEdit) {
        guard edit.state != .opening else { return }
        guard let editor = Self.editor else { return show(Notice(title: "No Editor", message: "Choose an app in the ••• menu of the pane.")) }
        NSWorkspace.shared.open([URL(fileURLWithPath: edit.file)], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
    }

    /// The one the user chose, or the one that opens plain text.
    static var editor: URL? {
        if let path = UserDefaults.standard.string(forKey: SettingKey.fileEditor), FileManager.default.fileExists(atPath: path) { return URL(fileURLWithPath: path) }
        return NSWorkspace.shared.urlForApplication(toOpen: .plainText)
    }

    private func check(_ edit: FileEdit) {
        guard edits.contains(where: { $0.id == edit.id }), edit.hasUnsent, edit.state != .sending, edit.state != .asking else { return }
        send(edit, overwriting: false)
    }

    func send(_ edit: FileEdit, overwriting: Bool) {
        edit.state = .sending
        Task {
            do {
                // Some editors save in several steps.
                try await Task.sleep(for: .milliseconds(300))
                let place = try await place(edit.spot), saved = edit.saved
                let now = try await place.entry(edit.path, follow: true)
                if !overwriting, now?.size != edit.known?.size || now?.modified != edit.known?.modified {
                    edit.state = .asking
                    return ask(.overwrite(edit))
                }
                try await FileCopy(from: edit.file, in: mac, to: edit.path, in: place).run(replacing: true)
                edit.known = try await place.entry(edit.path, follow: true)
                (edit.sent, edit.state) = (saved, .sentAt(.now))
                refresh(FilePath.parent(edit.path), on: edit.spot)
                // Saved again meanwhile.
                check(edit)
            } catch FileError.changedMeanwhile { send(edit, overwriting: overwriting) } catch { edit.state = .failed(Self.explain(error, edit.spot)) }
        }
    }

    /// Ends editing. What wasn't sent goes to the Trash rather than away.
    func stop(_ edit: FileEdit) {
        questions.removeAll { if case .overwrite(let other) = $0 { other.id == edit.id } else { false } }
        drop(edit)
    }

    private func drop(_ edit: FileEdit) {
        edits.removeAll { $0.id == edit.id }
        edit.stopWatching()
        let folder = URL(fileURLWithPath: edit.folder)
        if edit.hasUnsent { try? FileManager.default.trashItem(at: folder, resultingItemURL: nil) } else { try? FileManager.default.removeItem(at: folder) }
    }

    #if DEBUG
    /// For `WindowSnapshot`.
    var summary: String {
        let panes = [left, right].map { "\($0.spot?.title ?? "-"):\($0.path) \($0.shown.map(\.name)) sel:\($0.selection.sorted()) \($0.problem ?? "")" }
        return "\(panes) sync:\(sync.map { "\($0.from.path)>\($0.to.path) \($0.isComparing) \($0.preview?.items.map { "\($0.action) \($0.path)" } ?? []) off:\($0.off.count) \($0.problem ?? "")" } ?? "-") transfers:\(transfers.map { "\($0.name) \($0.state) \($0.bytes)/\($0.size) removed:\($0.removed) \($0.problems.map(\.reason))" }) jobs:\(jobs.map { "\($0.title) \($0.done)/\($0.names.count) removed:\($0.removed) shown:\($0.isShown)" }) edits:\(edits.map { "\($0.file) \($0.state)" }) questions:\(questions.count)"
    }
    #endif

    // MARK: Quitting

    private var openJobs: Int { jobs.count { !$0.isUpdating } }
    var hasWork: Bool { transfers.contains { !$0.isOver } || !edits.isEmpty || openJobs > 0 }
    var quitWarning: String {
        var parts: [String] = []
        let copies = transfers.count { !$0.isOver }, unsent = edits.count(where: \.hasUnsent)
        if copies > 0 { parts.append(copies == 1 ? "A copy isn’t finished. The part that arrived stays, and copying the file again goes on from there." : "\(copies) copies aren’t finished. The parts that arrived stay, and copying the files again goes on from there.") }
        if openJobs > 0 { parts.append("Files are still being deleted or changed. Quitting can stop that halfway.") }
        if unsent > 0 { parts.append(unsent == 1 ? "A file you edited hasn’t reached its server. Quitting moves it to the Trash." : "\(unsent) files you edited haven’t reached their servers. Quitting moves them to the Trash.") }
        if edits.count > unsent { parts.append("What you save in an editor after quitting no longer reaches the server.") }
        return parts.joined(separator: " ")
    }

    func quit() {
        edits.forEach(drop)
        connections.keys.forEach(close)
    }
}

/// One folder made like another.
@Observable
final class FolderSync: Identifiable {
    struct Side { let spot: FileSpot, path: String }

    let id = UUID()
    let first: Side, second: Side
    var isTurned = false { didSet { forget() } }
    var deletes = false { didSet { forget() } }
    /// Names with spaces between them.
    var leavesOut = UserDefaults.standard.string(forKey: SettingKey.syncLeavesOut) ?? ".DS_Store" { didSet { if leavesOut != oldValue { forget() } } }
    fileprivate(set) var isComparing = false
    fileprivate(set) var preview: FileSync.Preview?
    fileprivate(set) var problem: String?
    /// What the user doesn't want from the preview, by id.
    var off: Set<String> = []
    @ObservationIgnored fileprivate var task: Task<Void, Never>?

    init(_ first: Side, _ second: Side) { (self.first, self.second) = (first, second) }

    var from: Side { isTurned ? second : first }
    var to: Side { isTurned ? first : second }
    var patterns: [String] { leavesOut.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init) }
    var chosen: [FileSync.Item] { preview?.items.filter { !off.contains($0.id) } ?? [] }

    /// A preview only counts for what it was made with.
    private func forget() {
        stop()
        (preview, problem, off) = (nil, nil, [])
    }
    func stop() {
        task?.cancel()
        isComparing = false
    }
    fileprivate func keepLeavesOut() { UserDefaults.standard.set(leavesOut, forKey: SettingKey.syncLeavesOut) }
    /// Replacing a newer file is only for those who ask for it.
    fileprivate func take(_ new: FileSync.Preview) { (preview, off) = (new, Set(new.items.filter(\.isTargetNewer).map(\.id))) }
}

/// A file of a server, bucket or drive as a link, for dragging between the panes.
enum FileLink {
    static func make(_ spot: FileSpot, _ path: String) -> URL {
        var link = URLComponents()
        (link.scheme, link.host, link.queryItems) = ("kitbag-file", "place", [URLQueryItem(name: "host", value: spot.key), URLQueryItem(name: "path", value: path)])
        return link.url!
    }

    static func read(_ url: URL) -> (key: String, path: String)? {
        guard url.scheme == "kitbag-file", let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let key = items.first(where: { $0.name == "host" })?.value, let path = items.first(where: { $0.name == "path" })?.value else { return nil }
        return (key, path)
    }
}
