import SSHVault
import SwiftUI

/// The open login with the edits that aren't saved yet.
@Observable
final class LoginDraft {
    struct Row: Identifiable {
        let id = UUID()
        var field: Login.Field
        var isShown = false
    }

    struct Address: Identifiable {
        let id = UUID()
        var text: String
    }

    /// `nil` until a new login is saved.
    private(set) var id: UUID?
    private var original: Login.Content
    var title = ""
    var username = ""
    var password = ""
    var codeKey = ""
    var notes = ""
    var websites: [Address] = []
    var rows: [Row] = []
    var isPasswordShown = false
    var showsHistory = false

    init(_ login: Login) {
        id = login.id
        original = login.content
        revert()
    }

    init(new content: Login.Content) {
        original = content
        revert()
        isPasswordShown = true
    }

    var content: Login.Content {
        Login.Content(title: title.trimmingCharacters(in: .whitespaces), username: username, password: password,
                      websites: websites.map { $0.text.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }, codeKey: codeKey.trimmingCharacters(in: .whitespacesAndNewlines), notes: notes,
                      fields: rows.map(\.field).filter { !$0.name.isEmpty || !$0.value.isEmpty })
    }

    var isChanged: Bool { content != original }
    var canSave: Bool { isChanged && problem == nil }

    var problem: String? {
        let content = content
        if content.title.isEmpty { return "The login needs a title." }
        if let address = content.websites.first(where: { Website($0) == nil }) { return "“\(address)” isn’t a website. Write it like github.com." }
        if !content.codeKey.isEmpty, content.code == nil { return "The key for one-time codes isn’t valid. Paste the key or the otpauth address the site shows." }
        if content.fields.contains(where: \.name.isEmpty) { return "A field has no name." }
        return nil
    }

    func revert() {
        (title, username, password, codeKey, notes) = (original.title, original.username, original.password, original.codeKey, original.notes)
        websites = original.websites.map { Address(text: $0) }
        rows = original.fields.map { Row(field: $0) }
        if websites.isEmpty { websites = [Address(text: "")] }
    }

    /// Typing done while it was being saved stays an unsaved change.
    func saved(as id: UUID, _ content: Login.Content) { (self.id, original, isPasswordShown) = (id, content, false) }

    /// Takes over what another Mac changed, unless there are edits here.
    func update(from login: Login) {
        guard !isChanged, login.content != original else { return }
        original = login.content
        revert()
    }
}
