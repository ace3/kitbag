import AppKit
import Snippets
import SSHRuntime

/// The snippets of the folder the user chose. What is typed is saved on its own.
@Observable
final class SnippetsModel {
    enum Phase: Equatable { case noFolder, loading, ready, failed(String) }

    /// A snippet on its way to a terminal.
    struct Sending: Identifiable {
        let id = UUID()
        let title: String
        let code: String
        let language: String
        var runs = false
        /// The terminal it was picked for.
        var session: UUID?
    }

    private(set) var phase = Phase.noFolder
    private(set) var snippets: [Snippet] = []
    private(set) var folders: [String] = []
    private(set) var unreadable: [String] = []
    private(set) var open: SnippetDraft?
    private(set) var isImporting = false
    var sending: Sending?
    @ObservationIgnored var show: (Notice) -> Void = { _ in }

    @ObservationIgnored private let home: String
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var watched: Set<String> = []
    /// Counts what this app changes, so an older reading of the folder is never taken for a newer one.
    @ObservationIgnored private var changeNumber = 0
    @ObservationIgnored private var readNumber = 0
    @ObservationIgnored private var saving: Task<Void, Never>?

    init(home: String, defaults: UserDefaults) {
        (self.home, self.defaults) = (home, defaults)
        if path != nil { phase = .loading }
    }

    // MARK: Folder

    var path: String? {
        access(keyPath: \.path)
        return defaults.string(forKey: SettingKey.snippetFolder).map { $0.hasPrefix("~/") ? home + $0.dropFirst() : $0 }
    }

    private var store: SnippetFolder? { path.map { SnippetFolder($0) } }

    /// Returns whether one was chosen.
    @discardableResult
    func chooseFolder() -> Bool {
        guard flush() else { return false }
        let panel = NSOpenPanel()
        panel.message = "Choose the folder for your snippets. They are Markdown files that any app can read."
        panel.prompt = "Use Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = path.map { URL(fileURLWithPath: $0) } ?? URL(fileURLWithPath: "\(home)/Documents")
        guard panel.runModal() == .OK, let new = panel.url?.path else { return false }
        use(new)
        return true
    }

    func use(_ new: String) {
        withMutation(keyPath: \.path) { defaults.set(new.hasPrefix(home + "/") ? "~" + new.dropFirst(home.count) : new, forKey: SettingKey.snippetFolder) }
        (open, snippets, folders, unreadable) = (nil, [], [], [])
        (watcher, watched, phase) = (nil, [], .loading)
        changeNumber += 1
        Task { await reload() }
    }

    /// Only once needed, because macOS may ask whether the app may see the folder.
    func loadIfNeeded() { if phase == .loading, watcher == nil { Task { await reload() } } }

    func reload() async {
        guard let store else { return }
        readNumber += 1
        let number = readNumber, changes = changeNumber
        let result = await Task.detached { Result { try store.read() } }.value
        guard number == readNumber else { return }
        guard changes == changeNumber else { return await reload() }
        switch result {
        case .failure(let error):
            phase = .failed(error as? SnippetError == .tooMany ? "There are too many files in it for a folder of snippets." : error.localizedDescription)
            watcher = nil
            watched = []
        case .success(let new):
            phase = .ready
            if snippets != new.snippets { snippets = new.snippets }
            if folders != new.folders { folders = new.folders }
            unreadable = new.unreadable
            watch(Set([store.root] + new.folders.map(store.full)))
            // What is being typed wins until it is saved, which then finds the difference.
            if let open, !open.isChanged {
                if let text = new.texts[open.snippet.path] { if text != open.diskText { open.load(text) } } else { self.open = nil }
            }
        }
    }

    private func watch(_ folders: Set<String>) {
        guard folders != watched || watcher == nil else { return }
        watched = folders
        watcher = FolderWatcher(folders) { [weak self] in Task { @MainActor in await self?.reload() } }
    }

    // MARK: Editing

    func select(_ snippet: Snippet?) {
        guard snippet?.path != open?.snippet.path, flush() else { return }
        guard let snippet, let store else { open = nil; return }
        // Read again: the list may be a moment old.
        guard let text = try? String(contentsOfFile: store.full(snippet.path), encoding: .utf8) else { open = nil; Task { await reload() }; return }
        open = SnippetDraft(text, path: snippet.path) { [weak self] in self?.saveSoon() }
    }

    private func saveSoon() {
        saving?.cancel()
        saving = Task {
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled { save() }
        }
    }

    /// Keeps what was typed. `false` if that isn't possible now.
    @discardableResult
    func flush() -> Bool {
        saving?.cancel()
        return save()
    }

    @discardableResult
    private func save() -> Bool {
        guard let open, open.isChanged, let store else { return true }
        changeNumber += 1
        do {
            try store.save(open.snippet, replacing: open.diskText)
            open.saved(open.snippet)
            keep(open.snippet, insteadOf: open.snippet.path)
        } catch let error as SnippetError where error == .changed || error == .gone {
            do {
                let old = open.snippet, new = try store.add(old, in: old.folder, numbersTitle: true)
                open.saved(new)
                snippets.append(new)
                show(Notice(title: "“\(old.title)” Was Changed by Another App", message: error == .gone ? "It was moved or deleted while you were editing it. Your version was saved again." : "Its version was kept. Yours was saved next to it as “\(new.title)”."))
                Task { await reload() }
            } catch { return fail(open, error) }
        } catch { return fail(open, error) }
        return true
    }

    private func fail(_ draft: SnippetDraft, _ error: Error) -> Bool {
        draft.problem = explain(error)
        return false
    }

    private func keep(_ snippet: Snippet, insteadOf path: String) {
        if let index = snippets.firstIndex(where: { $0.path == path }) { snippets[index] = snippet } else { snippets.append(snippet) }
    }

    private func explain(_ error: Error) -> String {
        switch error {
        case SnippetError.badName(let name): "“\(name)” can’t be a folder name. Write it like Servers/Web, without a dot at the start."
        case SnippetError.exists(let path): "“\(path)” already exists."
        case SnippetError.gone: "Another app moved or deleted it."
        default: error.localizedDescription
        }
    }

    // MARK: Files

    func add(_ snippet: Snippet, in folder: String) {
        guard flush(), let store else { return }
        changeNumber += 1
        do {
            let new = try store.add(snippet, in: folder, numbersTitle: true)
            snippets.append(new)
            select(new)
            Task { await reload() }
        } catch { show(Notice(title: "Can’t Make the Snippet", message: explain(error))) }
    }

    /// Another title or folder. Returns whether it worked.
    @discardableResult
    func move(_ snippet: Snippet, title: String? = nil, folder: String? = nil) -> Bool {
        let title = (title ?? snippet.title).split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let folder = (folder ?? snippet.folder).split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "/")
        guard !title.isEmpty, title != snippet.title || folder != snippet.folder, flush(), let store else { return false }
        changeNumber += 1
        do {
            // After saving, the open one is newer than what the list gave.
            let isOpen = open?.snippet.path == snippet.path, old = isOpen ? open!.snippet : snippet
            let text = isOpen ? open!.diskText : try String(contentsOfFile: store.full(old.path), encoding: .utf8)
            let new = try store.move(old, title: title, folder: folder)
            // The file is there from now on, whether or not its title can be written.
            keep(new, insteadOf: old.path)
            if isOpen { open!.moved(new) }
            if title != old.title {
                try store.save(new, replacing: text)
                if isOpen { open!.saved(new) }
            }
            Task { await reload() }
            return true
        } catch {
            show(Notice(title: "Can’t Move “\(snippet.title)”", message: explain(error)))
            Task { await reload() }
            return false
        }
    }

    func setPinned(_ snippet: Snippet, _ isPinned: Bool) {
        if open?.snippet.path == snippet.path { open!.snippet.isPinned = isPinned; flush(); return }
        guard let store, let text = try? String(contentsOfFile: store.full(snippet.path), encoding: .utf8) else { return }
        var new = Snippet(text: text, path: snippet.path)
        new.isPinned = isPinned
        changeNumber += 1
        do {
            try store.save(new, replacing: text)
            keep(new, insteadOf: new.path)
        } catch { show(Notice(title: "Can’t Change “\(snippet.title)”", message: explain(error))) }
    }

    func duplicate(_ snippet: Snippet) {
        guard flush() else { return }
        var copy = snippets.first { $0.path == snippet.path } ?? snippet
        copy.title += " copy"
        copy.abbreviation = ""
        copy.created = Date()
        add(copy, in: copy.folder)
    }

    func trash(_ snippet: Snippet) {
        guard let store else { return }
        // The file in the Trash should have the latest text.
        if open?.snippet.path == snippet.path { guard flush() else { return } }
        let path = snippet.path
        changeNumber += 1
        do {
            try store.trash(snippet)
            if open?.snippet.path == path { open = nil }
            snippets.removeAll { $0.path == path }
        } catch { show(Notice(title: "Can’t Delete “\(snippet.title)”", message: error.localizedDescription)) }
    }

    func reveal(_ snippet: Snippet?) {
        guard let store else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: store.full(snippet?.path ?? ""))])
    }

    /// Straight to the clipboard, or through the sheet if something has to be filled in first.
    func copy(_ code: String, _ language: String, title: String) {
        if FillIn.all(in: code, language).isEmpty {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(code, forType: .string)
        } else { sending = Sending(title: title, code: code, language: language) }
    }

    // MARK: Import

    func chooseImport() {
        guard flush() else { return }
        let panel = NSOpenPanel()
        panel.message = "Choose the file that SnippetsLab wrote with Library > Export > JSON Document."
        panel.prompt = "Import"
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url { Task { await importSnippets(url) } }
    }

    func importSnippets(_ url: URL) async {
        guard let store, !isImporting else { return }
        isImporting = true
        defer { isImporting = false }
        let result = await Task.detached {
            Result {
                let file = try SnippetsLabFile(Data(contentsOf: url))
                return (try file.write(to: store), file.trashed)
            }
        }.value
        changeNumber += 1
        await reload()
        switch result {
        case .success(let ((name, count), trashed)):
            show(Notice(title: count == 1 ? "1 Snippet Was Imported" : "\(count) Snippets Were Imported", message: "They are in the folder “\(name)”. SnippetsLab keeps its own." + (trashed == 0 ? "" : " \(trashed) in SnippetsLab’s Trash \(trashed == 1 ? "was" : "were") left out.")))
        case .failure(is SnippetsLabFile.Problem):
            show(Notice(title: "This Isn’t a SnippetsLab Export", message: "In SnippetsLab, choose Library > Export > JSON Document, then pick that file here."))
        case .failure(let error):
            show(Notice(title: "Can’t Import the Snippets", message: "Some may have been written already, in a new folder called SnippetsLab. \(error.localizedDescription)"))
        }
    }
}

/// The open snippet.
@Observable
final class SnippetDraft: Identifiable {
    var snippet: Snippet { didSet { if snippet != oldValue { problem = nil; if isChanged { onChange() } } } }
    /// Why it couldn't be saved.
    var problem: String?
    /// What the file says as far as this app knows.
    @ObservationIgnored private(set) var diskText: String
    private var loaded: Snippet
    @ObservationIgnored private let onChange: () -> Void

    var isChanged: Bool { snippet != loaded }

    fileprivate init(_ text: String, path: String, onChange: @escaping () -> Void) {
        let snippet = Snippet(text: text, path: path)
        (self.snippet, loaded, diskText, self.onChange) = (snippet, snippet, text, onChange)
    }

    fileprivate func load(_ text: String) {
        diskText = text
        var new = Snippet(text: text, path: snippet.path)
        // The same editors stay on the page.
        for index in new.parts.indices.prefix(snippet.parts.count) { new.parts[index].id = snippet.parts[index].id }
        loaded = new
        snippet = new
    }

    fileprivate func saved(_ new: Snippet) {
        diskText = new.text
        loaded = new
        snippet = new
        problem = nil
    }

    /// The file's name changed, not yet what it says.
    fileprivate func moved(_ new: Snippet) {
        loaded = new
        snippet = new
    }
}
