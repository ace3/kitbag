import AppKit
import Calculator
import SSHRuntime
import TextFolders
import UniformTypeIdentifiers

typealias Calculation = Calculator.Sheet

/// One quick calculation that is always there, and sheets as text files in a folder the user can choose.
/// What is typed is saved on its own.
@Observable
final class CalculatorModel {
    enum Phase: Equatable { case noFolder, loading, ready, failed(String) }

    /// Of the folder.
    private(set) var phase = Phase.noFolder
    /// What the sheets say, by path.
    private(set) var texts: [String: String] = [:]
    /// When each sheet was last changed, by path.
    private(set) var dates: [String: Date] = [:]
    private(set) var folders: [String] = []
    private(set) var unreadable: [String] = []
    /// Also in the window of the shortcut.
    let quick: SheetDraft
    private(set) var open: SheetDraft
    @ObservationIgnored var show: (Notice) -> Void = { _ in }

    @ObservationIgnored private let home: String
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var watched: Set<String> = []
    /// Counts what this app changes, so an older reading of the folder is never taken for a newer one.
    @ObservationIgnored private var changeNumber = 0
    @ObservationIgnored private var readNumber = 0
    @ObservationIgnored private var saving: Task<Void, Never>?
    /// What the names for every sheet stand for.
    @ObservationIgnored private var shared: Calculation.Shared

    init(home: String, defaults: UserDefaults) {
        (self.home, self.defaults) = (home, defaults)
        shared = Calculation(defaults.string(forKey: SettingKey.calculatorNames) ?? "").shared
        quick = SheetDraft(defaults.string(forKey: SettingKey.quickCalculation) ?? "", path: nil, names: shared)
        open = quick
        quick.onChange = { [weak self] in self?.saveSoon() }
        if path != nil { phase = .loading }
    }

    /// Names that every sheet can use, written as the lines of a sheet: `unit = 10^3`.
    var definitions: String {
        get {
            access(keyPath: \.definitions)
            return defaults.string(forKey: SettingKey.calculatorNames) ?? ""
        }
        set {
            withMutation(keyPath: \.definitions) { defaults.set(newValue, forKey: SettingKey.calculatorNames) }
            shared = Calculation(newValue).shared
            (quick.names, open.names) = (shared, shared)
        }
    }

    /// The sheets that stay at the top of the list, by path.
    private(set) var pinned: [String] {
        get {
            access(keyPath: \.pinned)
            return defaults.stringArray(forKey: SettingKey.calculatorPinned) ?? []
        }
        set { withMutation(keyPath: \.pinned) { defaults.set(newValue, forKey: SettingKey.calculatorPinned) } }
    }

    func setPinned(_ isPinned: Bool, _ path: String) {
        pinned.removeAll { $0 == path }
        if isPinned { pinned.append(path) }
    }

    // MARK: From Soulver

    /// Asks for a Soulver 3 sheetbook and copies its sheets into a folder of their own.
    func importSoulver() {
        guard flush(), path != nil || chooseFolder() else { return }
        let panel = NSOpenPanel(), soulver = "\(home)/Library/Application Support/app.soulver.mac"
        panel.message = "Choose your Soulver 3 sheetbook. Its sheets are copied, and Soulver’s file stays as it is."
        panel.prompt = "Import"
        panel.allowedContentTypes = [UTType(filenameExtension: "sheetbook") ?? .data]
        panel.allowsOtherFileTypes = true
        if FileManager.default.fileExists(atPath: soulver) { panel.directoryURL = URL(fileURLWithPath: soulver) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await importSoulver(url) }
    }

    func importSoulver(_ url: URL) async {
        guard let store else { return }
        changeNumber += 1
        let result = await Task.detached { () -> Result<(book: SoulverBook, folder: String, pinned: [String]), Error> in
            Result {
                let book = try SoulverBook(Data(contentsOf: url))
                // Never among sheets that are already there.
                var folder = "Soulver", number = 2, pinned: [String] = []
                while FileManager.default.fileExists(atPath: store.full(folder)) { (folder, number) = ("Soulver \(number)", number + 1) }
                for page in book.pages {
                    let path = try store.add(page.title, in: page.folder.isEmpty ? folder : "\(folder)/\(page.folder)") { _ in page.text }
                    store.setDates(of: path, made: page.made, edited: page.edited)
                    if page.isPinned { pinned.append(path) }
                }
                return (book, folder, pinned)
            }
        }.value
        await reload()
        switch result {
        case .failure(let error):
            show(Notice(title: "Can’t Import From Soulver", message: error is SoulverBook.Problem ? "This isn’t a Soulver 3 sheetbook." : explain(error)))
        case .success(let done):
            guard !done.book.pages.isEmpty else { return show(Notice(title: "Nothing to Import", message: "This sheetbook has no sheets.")) }
            pinned += done.pinned
            // Soulver's names for every sheet, unless there is one with that name already.
            let new = done.book.names.filter { line in Calculation(line).names.keys.contains { shared.names[$0] == nil } }
            if !new.isEmpty { definitions = (definitions.split(whereSeparator: \.isNewline).map(String.init) + new).joined(separator: "\n") }
            let count = done.book.pages.count, format = Format(places: 0)
            var message = "They are in the folder “\(done.folder)”, with the dates they had in Soulver."
            if done.book.answered > 0 { message += " \(Value(Decimal(done.book.same)).text(format)) of \(Value(Decimal(done.book.answered)).text(format)) answers are the same as in Soulver." }
            if done.book.trashed > 0 { message += done.book.trashed == 1 ? " 1 sheet in Soulver’s trash was left out." : " \(done.book.trashed) sheets in Soulver’s trash were left out." }
            if !new.isEmpty { message += new.count == 1 ? " 1 name for every sheet was added in Settings." : " \(new.count) names for every sheet were added in Settings." }
            show(Notice(title: count == 1 ? "Imported 1 Sheet From Soulver" : "Imported \(count) Sheets From Soulver", message: message))
        }
    }

    // MARK: Folder

    var path: String? {
        access(keyPath: \.path)
        return defaults.string(forKey: SettingKey.sheetFolder).map { $0.hasPrefix("~/") ? home + $0.dropFirst() : $0 }
    }

    private var store: TextFolder? { path.map { TextFolder($0, kind: "txt", maximumSize: 500_000) } }

    /// Returns whether one was chosen.
    @discardableResult
    func chooseFolder() -> Bool {
        guard flush() else { return false }
        let panel = NSOpenPanel()
        panel.message = "Choose the folder for your sheets. They are text files that any app can read."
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
        withMutation(keyPath: \.path) { defaults.set(new.hasPrefix(home + "/") ? "~" + new.dropFirst(home.count) : new, forKey: SettingKey.sheetFolder) }
        (open, texts, dates, folders, unreadable) = (quick, [:], [:], [], [])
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
            phase = .failed(error as? TextFolderError == .tooMany ? "There are too many files in it for a folder of sheets." : error.localizedDescription)
            watcher = nil
            watched = []
        case .success(let new):
            phase = .ready
            if texts != new.texts { texts = new.texts }
            if dates != new.dates { dates = new.dates }
            if folders != new.folders { folders = new.folders }
            unreadable = new.unreadable
            watch(Set([store.root] + new.folders.map(store.full)))
            // What is being typed wins until it is saved, which then finds the difference.
            if let path = open.path, !open.isChanged {
                if let text = new.texts[path] { if text != open.diskText { open.load(text) } } else { open = quick }
            }
        }
    }

    private func watch(_ folders: Set<String>) {
        guard folders != watched || watcher == nil else { return }
        watched = folders
        watcher = FolderWatcher(folders) { [weak self] in Task { @MainActor in await self?.reload() } }
    }

    // MARK: Editing

    /// `nil` is the quick calculation.
    func select(_ path: String?) {
        guard path != open.path, flush() else { return }
        guard let path, let store else { open = quick; return }
        // Read again: the list may be a moment old.
        guard let text = try? String(contentsOfFile: store.full(path), encoding: .utf8) else { Task { await reload() }; return }
        open = SheetDraft(text, path: path, names: shared)
        open.onChange = { [weak self] in self?.saveSoon() }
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
        if quick.isChanged {
            defaults.set(quick.text, forKey: SettingKey.quickCalculation)
            quick.saved(at: nil)
        }
        let open = open
        guard let path = open.path, open.isChanged, let store else { return true }
        changeNumber += 1
        do {
            try store.save(open.text, at: path, replacing: open.diskText)
            open.saved(at: path)
            (texts[path], dates[path]) = (open.text, .now)
        } catch let error as TextFolderError where error == .changed || error == .gone {
            do {
                let title = TextFolder.title(of: path), text = open.text
                let new = try store.add(title, in: Self.folder(of: path)) { _ in text }
                open.saved(at: new)
                (texts[new], dates[new]) = (text, .now)
                show(Notice(title: "“\(title)” Was Changed by Another App", message: error == .gone ? "It was moved or deleted while you were editing it. Your version was saved again." : "Its version was kept. Yours was saved next to it as “\(TextFolder.title(of: new))”."))
                Task { await reload() }
            } catch { return fail(open, error) }
        } catch { return fail(open, error) }
        return true
    }

    private func fail(_ draft: SheetDraft, _ error: Error) -> Bool {
        draft.problem = explain(error)
        return false
    }

    private func explain(_ error: Error) -> String {
        switch error {
        case TextFolderError.badName(let name): "“\(name)” can’t be a folder name. Write it like Work/Budget, without a dot at the start."
        case TextFolderError.exists(let path): "“\(path)” already exists."
        case TextFolderError.gone: "Another app moved or deleted it."
        default: error.localizedDescription
        }
    }

    // MARK: Files

    static func folder(of path: String) -> String { (path as NSString).deletingLastPathComponent }

    /// Returns whether it worked.
    @discardableResult
    func add(_ title: String, text: String = "", in folder: String = "") -> Bool {
        guard flush(), let store else { return false }
        changeNumber += 1
        do {
            let new = try store.add(title, in: folder) { _ in text }
            (texts[new], dates[new]) = (text, .now)
            select(new)
            Task { await reload() }
            return true
        } catch {
            show(Notice(title: "Can’t Make the Sheet", message: explain(error)))
            return false
        }
    }

    /// The quick calculation becomes a sheet of its own and starts empty again.
    func keepQuick(as title: String) {
        if add(title, text: quick.text) { quick.text = "" }
    }

    /// Another title or folder. Returns whether it worked.
    @discardableResult
    func move(_ path: String, title: String? = nil, folder: String? = nil) -> Bool {
        let old = TextFolder.title(of: path)
        let title = (title ?? old).split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let folder = (folder ?? Self.folder(of: path)).split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "/")
        guard !title.isEmpty, title != old || folder != Self.folder(of: path), flush(), let store else { return false }
        changeNumber += 1
        do {
            // Saving may have moved the open one.
            let new = try store.move(path, title: title, folder: folder)
            (texts[new], dates[new]) = (texts.removeValue(forKey: path), dates.removeValue(forKey: path))
            if let index = pinned.firstIndex(of: path) { pinned[index] = new }
            if open.path == path { open.path = new }
            Task { await reload() }
            return true
        } catch {
            show(Notice(title: "Can’t Move “\(old)”", message: explain(error)))
            Task { await reload() }
            return false
        }
    }

    func duplicate(_ path: String) {
        guard flush() else { return }
        add(TextFolder.title(of: path) + " copy", text: texts[path] ?? "", in: Self.folder(of: path))
    }

    func trash(_ path: String) {
        guard let store else { return }
        // The file in the Trash should have the latest text.
        if open.path == path { guard flush(), open.path == path else { return } }
        changeNumber += 1
        do {
            try store.trash(path)
            if open.path == path { open = quick }
            (texts[path], dates[path]) = (nil, nil)
            pinned.removeAll { $0 == path }
        } catch { show(Notice(title: "Can’t Delete “\(TextFolder.title(of: path))”", message: error.localizedDescription)) }
    }

    func reveal(_ path: String?) {
        guard let store else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: store.full(path ?? ""))])
    }
}

/// A text with its answers.
@Observable
final class SheetDraft {
    /// Below the folder. The quick calculation has none.
    fileprivate(set) var path: String?
    var text: String {
        didSet {
            guard text != oldValue else { return }
            problem = nil
            calculate()
            if isChanged { onChange() }
        }
    }
    private(set) var sheet: Calculation
    /// Why it couldn't be saved.
    fileprivate(set) var problem: String?
    /// What the file says as far as this app knows.
    @ObservationIgnored fileprivate private(set) var diskText: String
    @ObservationIgnored fileprivate var onChange: () -> Void = {}
    @ObservationIgnored private var calculating: Task<Void, Never>?
    /// Names and rates from elsewhere, which every line can use.
    @ObservationIgnored fileprivate var names: Calculation.Shared { didSet { if names != oldValue { calculate() } } }

    var isChanged: Bool { text != diskText }
    var title: String { path.map(TextFolder.title) ?? "Quick calculation" }

    fileprivate init(_ text: String, path: String?, names: Calculation.Shared) {
        (self.text, self.path, diskText, self.names, sheet) = (text, path, text, names, Calculation(text, shared: names))
    }

    private func calculate() {
        calculating?.cancel()
        if text.utf16.count < 20_000 { sheet = Calculation(text, shared: names); return }
        // Typing in a very long one doesn't wait for the answers.
        calculating = Task { [text, names] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            let new = await Task.detached { Calculation(text, shared: names) }.value
            if !Task.isCancelled { sheet = new }
        }
    }

    fileprivate func load(_ new: String) {
        diskText = new
        text = new
    }

    fileprivate func saved(at path: String?) {
        diskText = text
        if self.path != path { self.path = path }
        problem = nil
    }
}
