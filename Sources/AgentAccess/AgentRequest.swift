import Foundation
import SSHVault

/// What the agent is told when something can't be done. Never contains a value.
public struct AgentError: Error, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
}

/// Names one value: `myapp/staging/db#password`, `…#replica.host`, `…#hosts.0`, or a whole secret without `#`.
public struct SecretReference: Hashable, Sendable, CustomStringConvertible {
    public let path: String
    public let field: String?

    public init(_ text: String) throws {
        let parts = text.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard Secret.isValidPath(parts[0].hasPrefix(Login.agentPrefix) ? String(parts[0].dropFirst(Login.agentPrefix.count)) : parts[0]), parts.count == 1 || !parts[1].isEmpty, !Shown.hasHiddenCharacters(text), text.utf8.count <= 500 else {
            throw AgentError("A secret is named like myapp/staging/db#password.")
        }
        path = parts[0]
        field = parts.count == 1 ? nil : parts[1]
    }

    public var description: String { field.map { "\(path)#\($0)" } ?? path }

    /// `nil` if there is no such field. A field's own name may have dots, so the longest name that fits is tried too.
    func value(in secret: JSONValue) -> JSONValue? { field.map { Self.find($0[...], in: secret) } ?? secret }

    private static func find(_ rest: Substring, in value: JSONValue) -> JSONValue? {
        switch value {
        case .object(let fields):
            if let exact = fields.first(where: { $0.name == rest }) { return exact.value }
            for field in fields where !field.name.isEmpty && rest.hasPrefix(field.name + ".") {
                if let found = find(rest.dropFirst(field.name.count + 1), in: field.value) { return found }
            }
            return nil
        case .array(let values):
            let parts = rest.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
            guard let index = Int(parts[0]), values.indices.contains(index) else { return nil }
            return parts.count == 1 ? values[index] : find(parts[1], in: values[index])
        default: return nil
        }
    }
}

extension JSONValue {
    /// As a program gets it: text as it is, everything else as JSON.
    var plainText: String { if case .string(let text) = self { text } else { compact } }

    /// Names of the values inside, with dots, as a reference uses them.
    var fieldNames: [String] {
        (fields ?? []).flatMap { field in
            if case .object(let inner) = field.value, !inner.isEmpty { return field.value.fieldNames.map { "\(field.name).\($0)" } }
            return [field.name]
        }
    }
}

public enum Shown {
    /// Characters that could make a command look like another one: invisible ones, and those that turn the direction of text.
    public static func hasHiddenCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            if scalar == "\n" || scalar == "\t" { return false }
            return switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned: true
            // Looks like a space, but isn't one to a shell.
            case .spaceSeparator: scalar != " "
            default: scalar.properties.isDefaultIgnorableCodePoint
            }
        }
    }

    /// A program's name for itself, short and without tricks.
    static func name(_ text: String) -> String {
        let name = String(text.filter { !hasHiddenCharacters(String($0)) && $0 != "\n" && $0 != "\t" }.prefix(60)).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "Unknown program" : name
    }
}

/// One call of a tool, checked for everything that can be checked without the vault.
public enum AgentRequest: Sendable, Equatable {
    public struct Variable: Hashable, Sendable {
        public let name: String
        public let secret: SecretReference
    }

    public struct Command: Hashable, Sendable {
        public let line: String
        /// The real path, whatever links the agent named.
        public let folder: String
        /// Sorted by name.
        public let variables: [Variable]
    }

    case list
    case run(Command)
    case read(SecretReference)
    /// The fields named in `random` get values the agent never sees.
    case add(path: String, value: JSONValue, random: [String])
    case listHosts
    case runOnHost(name: String, line: String)

    public static let maximumCommand = 8 * 1024

    public init(tool: String, arguments: JSONValue) throws {
        let known: Set<String> = switch tool {
        case "list_secrets": []
        case "run_command": ["command", "directory", "secrets"]
        case "read_secret": ["secret"]
        case "add_secret": ["path", "fields", "random_fields"]
        case "list_hosts": []
        case "run_on_host": ["host", "command"]
        default: throw AgentError("There is no tool called “\(Shown.name(tool))”.")
        }
        if let other = arguments.fields?.first(where: { !known.contains($0.name) }) { throw AgentError("\(tool) has no argument “\(Shown.name(other.name))”.") }
        func text(_ name: String) throws -> String {
            guard case .string(let text)? = arguments[name], !text.isEmpty else { throw AgentError("\(tool) needs “\(name)” as text.") }
            return text
        }

        func command() throws -> String {
            let line = try text("command")
            guard line.utf8.count <= Self.maximumCommand else { throw AgentError("The command is too long to be checked by a person. Put it in a script file and run that.") }
            guard !Shown.hasHiddenCharacters(line) else { throw AgentError("The command has invisible or control characters. Write it without them.") }
            return line
        }

        switch tool {
        case "list_hosts": self = .listHosts
        case "run_on_host": self = .runOnHost(name: try text("host"), line: try command())
        case "run_command":
            let line = try command()
            let folder = try text("directory")
            var isFolder: ObjCBool = false
            guard folder.hasPrefix("/"), let real = realpath(folder, nil) else { throw AgentError("“directory” has to be the full path of a folder that exists.") }
            defer { free(real) }
            let path = String(cString: real)
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue, !Shown.hasHiddenCharacters(path), !path.contains("\n") else { throw AgentError("“directory” has to be the full path of a folder that exists.") }
            guard let secrets = arguments["secrets"]?.fields, !secrets.isEmpty else {
                throw AgentError("run_command needs “secrets”, such as {\"DB_PASSWORD\": \"myapp/staging/db#password\"}. Run commands without secrets yourself.")
            }
            guard secrets.count <= 50 else { throw AgentError("That is too many secrets for one command.") }
            let variables = try secrets.map { field in
                guard field.name.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]{0,99}/) != nil else { throw AgentError("“\(Shown.name(field.name))” can’t be the name of an environment variable.") }
                guard case .string(let reference) = field.value else { throw AgentError("Each secret is named like myapp/staging/db#password.") }
                return Variable(name: field.name, secret: try SecretReference(reference))
            }
            self = .run(Command(line: line, folder: path, variables: variables.sorted { $0.name < $1.name }))
        case "read_secret": self = .read(try SecretReference(text("secret")))
        case "add_secret":
            let path = try text("path")
            guard Secret.isValidPath(path) else { throw AgentError("Use letters, numbers and . _ - @ + for the path, with a slash between its parts, such as myapp/staging/db.") }
            let value = arguments["fields"] ?? .object([])
            guard let fields = value.fields else { throw AgentError("“fields” has to be an object.") }
            var random: [String] = []
            if let names = arguments["random_fields"] {
                guard case .array(let list) = names else { throw AgentError("“random_fields” has to be a list of names.") }
                random = try list.map { if case .string(let name) = $0 { name } else { throw AgentError("“random_fields” has to be a list of names.") } }
            }
            let names = fields.map(\.name) + random
            guard !names.isEmpty else { throw AgentError("A secret needs at least one field.") }
            guard Set(names).count == names.count, names.allSatisfy({ !$0.isEmpty && $0.count <= 100 && !Shown.hasHiddenCharacters($0) && !$0.contains("\n") }) else { throw AgentError("Each field needs its own short name.") }
            self = .add(path: path, value: value, random: random)
        default: self = .list
        }
    }
}
