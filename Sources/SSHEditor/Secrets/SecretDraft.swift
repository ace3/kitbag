import AppKit
import SSHVault

/// The open secret with the edits that aren't saved yet, as fields and as JSON.
@Observable
final class SecretDraft {
    enum Tab { case fields, json, history }

    struct Row: Identifiable {
        let id = UUID()
        var name: String
        var value: JSONValue
        var isShown = false

        var isBlank: Bool { name.isEmpty && value == .string("") }
    }

    /// `nil` until a new secret is saved.
    private(set) var id: UUID?
    var path: String
    private var original: JSONValue
    var rows: [Row]
    private(set) var tab = Tab.fields
    /// What the JSON tab shows. Every valid change goes to the rows at once.
    var text = "" { didSet { if text != oldValue { read() } } }
    private var textProblem: String?

    init(_ secret: Secret) {
        id = secret.id
        path = secret.path
        original = secret.value
        rows = Self.rows(of: secret.value)
    }

    init(newAt path: String) {
        self.path = path
        original = .object([])
        rows = [Row(name: "", value: .string(""), isShown: true)]
    }

    var value: JSONValue { .object(rows.filter { !$0.isBlank }.map { .init($0.name, $0.value) }) }
    var isChanged: Bool { textProblem != nil || value != original }
    var canSave: Bool { isChanged && problem == nil && value != .object([]) }

    var problem: String? {
        if let textProblem { return textProblem }
        let names = rows.filter { !$0.isBlank }.map(\.name)
        if names.contains("") { return "A field has no name." }
        return names.first { name in names.count { $0 == name } > 1 }.map { "“\($0)” is there twice." }
    }

    /// Stays on the JSON tab until its text is valid, or what was typed would be lost.
    func show(_ tab: Tab) {
        guard textProblem == nil else { return }
        self.tab = tab
        // Not kept readable for longer than it is on screen.
        text = tab == .json ? value.pretty : ""
    }

    func addRow() { rows.append(Row(name: "", value: .string(""), isShown: true)) }

    func revert() {
        textProblem = nil
        rows = Self.rows(of: original)
        if rows.isEmpty { addRow() }
        text = tab == .json ? value.pretty : ""
    }

    /// Typing done while it was being saved stays an unsaved change.
    func saved(as secret: Secret, _ value: JSONValue) {
        id = secret.id
        path = secret.path
        original = value
    }

    /// Takes over what another Mac changed, unless there are edits here.
    func update(from secret: Secret) {
        path = secret.path
        guard !isChanged, secret.value != original else { return }
        original = secret.value
        revert()
    }

    private func read() {
        guard tab == .json else { return }
        do {
            let new = try JSONValue(parsing: text)
            guard let fields = new.fields else { throw JSONError(line: 1, reason: "It has to start with { and have named fields.") }
            textProblem = nil
            if new != value { rows = fields.map { Row(name: $0.name, value: $0.value) } }
        } catch let error as JSONError { textProblem = "Line \(error.line): \(error.reason)" } catch { textProblem = error.localizedDescription }
    }

    private static func rows(of value: JSONValue) -> [Row] { (value.fields ?? []).map { Row(name: $0.name, value: $0.value) } }
}

/// Copies a secret so that it doesn't travel or linger: not to other devices, not into the lists of clipboard
/// managers that respect the mark, and gone after a minute.
enum SecretClipboard {
    static let seconds = 60

    static func copy(_ text: String) {
        let board = NSPasteboard.general
        board.prepareForNewContents(with: .currentHostOnly)
        board.setString(text, forType: .string)
        board.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        let count = board.changeCount
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            // Something copied since then stays.
            if board.changeCount == count { board.clearContents() }
        }
    }
}
