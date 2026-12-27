import AgentAccess
import Foundation
import SSHVault

/// What the service needs from the app.
public protocol BrowserHost: Sendable {
    /// `nil` while the vault is locked.
    func logins() async -> [Login]?
    func add(_ content: Login.Content) async throws
    func copy(_ text: String) async
    /// Shows the app, where the vault can be unlocked.
    func showUnlock() async
}

/// Answers the extension. It learns only which logins fit the page it asks about, and gets the values of one of them
/// when the user picks it.
public struct BrowserService: Sendable {
    private let host: any BrowserHost
    public init(host: any BrowserHost) { self.host = host }

    public func answer(_ request: String, _ arguments: JSONValue) async -> AgentService.Answer {
        do { return .init(text: JSONValue.object(try await fields(request, arguments)).compact, isError: false) } catch let error as AgentError { return .init(text: error.message, isError: true) } catch {
            return .init(text: "SSH Editor couldn’t do this.", isError: true)
        }
    }

    private func fields(_ request: String, _ arguments: JSONValue) async throws -> [JSONValue.Field] {
        func text(_ name: String) throws -> String {
            guard case .string(let text)? = arguments[name], text.utf8.count <= 8192 else { throw AgentError("The extension sent something SSH Editor doesn’t understand.") }
            return text
        }
        if request == "unlock" {
            await host.showUnlock()
            return []
        }
        let page = try text("url")
        guard let site = page.contains("://") ? Website(page) : nil else { throw AgentError("This page isn’t a website.") }
        guard let all = await host.logins() else { return [.init("state", .string("locked"))] }
        let logins = all.filter { login in login.content.websites.contains { Website($0)?.covers(page) == true } }

        switch request {
        case "logins":
            // The most exact address first, so a login for a part of the site comes before that of the whole site.
            func isExact(_ login: Login) -> Bool { login.content.websites.contains { Website($0)?.host == site.host } }
            return [
                .init("state", .string("open")), .init("site", .string(site.host)),
                .init("logins", .array((logins.filter(isExact) + logins.filter { !isExact($0) }).map { login in
                    .object([.init("id", .string(login.id.uuidString)), .init("title", .string(login.content.title)), .init("username", .string(login.content.username)), .init("hasCode", .bool(login.content.code != nil))])
                })),
            ]
        case "fill":
            // Looked up among those for this page, so no page gets another site's login whatever the extension asks.
            return Self.values(of: try login(try text("id"), in: logins).content)
        case "copy":
            let content = try login(try text("id"), in: logins).content
            let value = switch try text("field") {
            case "username": content.username
            case "password": content.password
            case "code": content.code?.code() ?? ""
            default: throw AgentError("There is no such field.")
            }
            guard !value.isEmpty else { throw AgentError("It is empty.") }
            await host.copy(value)
            return []
        case "add":
            let username = try text("username"), title = try text("title").trimmingCharacters(in: .whitespaces)
            guard !logins.contains(where: { $0.content.username.lowercased() == username.lowercased() }) else { throw AgentError("There is already a login with this username. Change it in SSH Editor.") }
            var content = Login.Content(title: title.isEmpty ? site.host : title, username: username, password: try text("password"), websites: [site.text])
            if content.password.isEmpty { content.password = PasswordMaker().make() }
            do { try await host.add(content) } catch let error as AgentError { throw error } catch { throw AgentError("SSH Editor couldn’t save it.") }
            return Self.values(of: content)
        default: throw AgentError("The extension is newer than SSH Editor. Update SSH Editor.")
        }
    }

    private func login(_ id: String, in logins: [Login]) throws -> Login {
        guard let login = logins.first(where: { $0.id.uuidString == id }) else { throw AgentError("This login isn’t for this page any more.") }
        return login
    }

    private static func values(of content: Login.Content) -> [JSONValue.Field] {
        [.init("username", .string(content.username)), .init("password", .string(content.password)), .init("code", .string(content.code?.code() ?? ""))]
    }
}
