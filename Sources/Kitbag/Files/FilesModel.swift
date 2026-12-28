import AppKit
import RemoteFiles

/// What a pane can show.
enum FileSpot: Hashable {
    case mac
    case server(String)

    var title: String { switch self { case .mac: "This Mac"; case .server(let alias): alias } }
    var symbol: String { self == .mac ? "laptopcomputer" : "server.rack" }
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
    @ObservationIgnored fileprivate var loading: Task<Void, Never>?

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
        case delete(FilePane, alias: String, folder: String, [FileEntry])
        case replace(FileTransfer, [String])
        case overwrite(FileEdit)

        var id: String {
            switch self {
            case .delete(_, let alias, let folder, let entries): "delete \(alias) \(folder) \(entries.map(\.name))"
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
    private(set) var transfers: [FileTransfer] = []
    private(set) var edits: [FileEdit] = []
    private(set) var questions: [Question] = []
    var permissions: Permissions?

    /// Asks for approval where a key wants it.
    @ObservationIgnored var connect: (String) async throws -> SFTPPlace = { _ in throw FileError.failed("Kitbag is quitting.") }
    @ObservationIgnored var show: (Notice) -> Void = { _ in }
    @ObservationIgnored let mac: LocalPlace
    @ObservationIgnored private let home: String

    init(home: String) { (self.home, mac) = (home, LocalPlace(home: home)) }

    // MARK: Connections

    private final class Connection {
        let task: Task<SFTPPlace, Error>
        var lastUse = ContinuousClock.now
        init(_ task: Task<SFTPPlace, Error>) { self.task = task }
    }
    /// One for each server, however many use it.
    @ObservationIgnored private var connections: [String: Connection] = [:]
    @ObservationIgnored private var cleaner: Task<Void, Never>?
    /// So a key that was approved once isn't usable all day.
    static let idleTime = Duration.seconds(15 * 60)

    func place(_ spot: FileSpot) async throws -> any FilePlace {
        guard case .server(let alias) = spot else { return mac }
        if let connection = connections[alias] {
            connection.lastUse = .now
            return try await connection.task.value
        }
        let connection = Connection(Task { try await connect(alias) })
        connections[alias] = connection
        do {
            let place = try await connection.task.value
            place.whenEnded { [weak self, weak connection] _ in
                Task { @MainActor in if let self, let connection, self.connections[alias] === connection { self.connections[alias] = nil } }
            }
            startCleaner()
            return place
        } catch {
            if connections[alias] === connection { connections[alias] = nil }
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
        for (alias, connection) in connections {
            let spot = FileSpot.server(alias)
            if transfers.contains(where: { $0.isActive && ($0.source == spot || $0.target == spot) }) || edits.contains(where: { $0.spot == spot && $0.state == .sending }) {
                connection.lastUse = .now
            } else if !shown.contains(spot) || connection.lastUse.duration(to: .now) > Self.idleTime {
                close(alias)
            }
        }
    }

    private func close(_ alias: String) {
        guard let connection = connections.removeValue(forKey: alias) else { return }
        connection.task.cancel()
        Task { try? await connection.task.value.disconnect() }
    }

    // MARK: Looking around

    func other(_ pane: FilePane) -> FilePane { pane === left ? right : left }

    /// Shows this Mac on the left the first time.
    func start() { if left.spot == nil { open(.mac, in: left) } }

    func open(_ spot: FileSpot, in pane: FilePane) {
        pane.loading?.cancel()
        (pane.spot, pane.path, pane.entries, pane.selection, pane.problem) = (spot, "", [], [], nil)
        go(to: nil, in: pane)
        closeUnused()
    }

    func reload(_ pane: FilePane) { go(to: pane.path.isEmpty ? nil : pane.path, in: pane) }
    func goUp(_ pane: FilePane) { go(to: FilePath.parent(pane.path), in: pane, selecting: FilePath.name(pane.path)) }

    /// `nil` is the home folder.
    func go(to folder: String?, in pane: FilePane, selecting name: String? = nil) {
        guard let spot = pane.spot else { return }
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
                (pane.path, pane.problem) = (path, nil)
                if !isSame { pane.selection = [] }
                pane.entries = entries
                if let name, pane.shown.contains(where: { $0.name == name }) { pane.selection = [name] }
            } catch {
                guard !Task.isCancelled else { return }
                // A folder that can't be opened is no reason to lose the one that is shown.
                if case .disconnected? = error as? FileError { pane.problem = Self.explain(error, spot) } else if pane.path.isEmpty { pane.problem = Self.explain(error, spot) } else {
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

    private func change(_ pane: FilePane, _ title: String, _ body: @escaping (any FilePlace) async throws -> Void) {
        guard let spot = pane.spot else { return }
        let folder = pane.path
        Task {
            do { try await body(place(spot)) } catch { show(Notice(title: title, message: Self.explain(error, spot))) }
            refresh(folder, on: spot)
        }
    }

    func makeFolder(_ name: String, in pane: FilePane) {
        guard FilePath.isSafe(name) else { return show(Notice(title: "Can’t Make “\(name)”", message: "A name can’t be empty or contain a slash.")) }
        let path = FilePath.join(pane.path, name)
        change(pane, "Can’t Make “\(name)”") { place in
            guard try await place.entry(path, follow: false) == nil else { throw FileError.exists }
            try await place.makeFolder(path)
        }
    }

    func rename(_ entry: FileEntry, to name: String, in pane: FilePane) {
        guard name != entry.name else { return }
        guard FilePath.isSafe(name) else { return show(Notice(title: "Can’t Rename “\(entry.name)”", message: "A name can’t be empty or contain a slash.")) }
        let folder = pane.path
        change(pane, "Can’t Rename “\(entry.name)”") { try await $0.move(FilePath.join(folder, entry.name), to: FilePath.join(folder, name), replacing: false) }
    }

    func setPermissions(_ target: Permissions, mode: UInt16, owner: UInt32?, group: UInt32?) {
        change(target.pane, "Can’t Change “\(target.entry.name)”") { place in
            // First, because changing the owner takes some permissions away.
            if let owner, let group, (owner, group) != (target.entry.owner, target.entry.group) { try await place.setOwner(target.path, owner: owner, group: group) }
            if mode != target.entry.mode { try await place.setMode(target.path, mode) }
        }
    }

    /// The Mac has a Trash. A server doesn't, so it asks first.
    func delete(_ entries: [FileEntry], in pane: FilePane) {
        guard !entries.isEmpty, let spot = pane.spot else { return }
        if let bad = entries.first(where: \.isUnreadable) { return show(Notice(title: "Can’t Delete “\(bad.name)”", message: "Its name isn’t readable text. Delete it in a terminal.")) }
        guard case .server(let alias) = spot else {
            let folder = pane.path
            Task {
                do { try await NSWorkspace.shared.recycle(entries.map { URL(fileURLWithPath: FilePath.join(folder, $0.name)) }) } catch { show(Notice(title: "Can’t Move It to the Trash", message: error.localizedDescription)) }
                refresh(folder, on: .mac)
            }
            return
        }
        ask(.delete(pane, alias: alias, folder: pane.path, entries))
    }

    private func ask(_ question: Question) { questions.append(question) }

    /// `yes` is deleting or replacing. For files that are there already, `false` skips them and `nil` stops the copy.
    func answer(_ question: Question, _ yes: Bool?) {
        guard questions.contains(where: { $0.id == question.id }) else { return }
        questions.removeAll { $0.id == question.id }
        switch question {
        case .delete(_, let alias, let folder, let entries):
            guard yes == true else { return }
            let spot = FileSpot.server(alias)
            Task {
                do {
                    let place = try await place(spot)
                    for entry in entries { try await FileTree.delete(FilePath.join(folder, entry.name), in: place) }
                } catch { show(Notice(title: "Not Everything Was Deleted", message: Self.explain(error, spot))) }
                refresh(folder, on: spot)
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
                guard let (alias, file) = FileLink.read(url), other.spot == .server(alias), FilePath.parent(file) == other.path, other.entries.contains(where: { $0.name == FilePath.name(file) && !$0.isUnreadable }) else { return nil }
                (spot, path) = (.server(alias), file)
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
                (transfer.problems, transfer.skipped) = await (transfer.copy.problems, transfer.copy.skipped)
                transfer.state = .done
            } catch {
                // Pausing and canceling set the state themselves.
                if transfer.isRunning { transfer.state = .failed(Self.explain(error, transfer.source == .mac ? transfer.target : transfer.source)) }
            }
            transfer.look()
            refresh(FilePath.parent(transfer.copy.to), on: transfer.target)
            pump()
        }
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
        guard case .server? = pane.spot, let spot = pane.spot else { return }
        let path = FilePath.join(pane.path, entry.name)
        if let open = edits.first(where: { $0.spot == spot && $0.path == path }) { return openEditor(open) }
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
        return "\(panes) transfers:\(transfers.map { "\($0.name) \($0.state) \($0.bytes)/\($0.size) \($0.problems.map(\.reason))" }) edits:\(edits.map { "\($0.file) \($0.state)" }) questions:\(questions.count)"
    }
    #endif

    // MARK: Quitting

    var hasWork: Bool { transfers.contains { !$0.isOver } || !edits.isEmpty }
    var quitWarning: String {
        var parts: [String] = []
        let copies = transfers.count { !$0.isOver }, unsent = edits.count(where: \.hasUnsent)
        if copies > 0 { parts.append(copies == 1 ? "A copy isn’t finished. The part that arrived stays, and copying the file again goes on from there." : "\(copies) copies aren’t finished. The parts that arrived stay, and copying the files again goes on from there.") }
        if unsent > 0 { parts.append(unsent == 1 ? "A file you edited hasn’t reached its server. Quitting moves it to the Trash." : "\(unsent) files you edited haven’t reached their servers. Quitting moves them to the Trash.") }
        if edits.count > unsent { parts.append("What you save in an editor after quitting no longer reaches the server.") }
        return parts.joined(separator: " ")
    }

    func quit() {
        edits.forEach(drop)
        connections.keys.forEach(close)
    }
}

/// A server's file as a link, for dragging between the panes.
enum FileLink {
    static func make(_ alias: String, _ path: String) -> URL {
        var link = URLComponents()
        (link.scheme, link.host, link.queryItems) = ("kitbag-file", "server", [URLQueryItem(name: "host", value: alias), URLQueryItem(name: "path", value: path)])
        return link.url!
    }

    static func read(_ url: URL) -> (alias: String, path: String)? {
        guard url.scheme == "kitbag-file", let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let alias = items.first(where: { $0.name == "host" })?.value, let path = items.first(where: { $0.name == "path" })?.value else { return nil }
        return (alias, path)
    }
}
