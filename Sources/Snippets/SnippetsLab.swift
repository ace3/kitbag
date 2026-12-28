import Foundation

/// Reads the JSON that SnippetsLab exports.
/// https://www.renfei.org/snippets-lab/manual/mac/tips-and-tricks/json-import.html
public struct SnippetsLabFile: Sendable {
    public enum Problem: Error { case notAnExport }

    /// With the folder each belongs in.
    public private(set) var snippets: [(folder: String, snippet: Snippet)] = []
    /// In SnippetsLab's Trash.
    public private(set) var trashed = 0

    private struct File: Decodable {
        struct Contents: Decodable { let folders: [Folder]?, snippets: [Item]?, tags: [Tag]? }
        struct Folder: Decodable { let title: String?, uuid: String?, children: [Folder]? }
        struct Tag: Decodable { let title: String?, uuid: String? }
        struct Item: Decodable { let title: String?, folder: String?, tags: [String]?, pinned: Bool?, dateCreated: String?, dateDeleted: String?, fragments: [Fragment]? }
        struct Fragment: Decodable { let title: String?, note: String?, content: String?, language: String? }
        let contents: Contents
    }

    public init(_ data: Data) throws {
        guard let contents = (try? JSONDecoder().decode(File.self, from: data))?.contents, contents.snippets != nil || contents.folders != nil else { throw Problem.notAnExport }
        var folders: [String: String] = [:]
        func walk(_ list: [File.Folder], _ parent: String) {
            for folder in list {
                let name = SnippetFolder.fileName(folder.title ?? ""), path = parent.isEmpty ? name : "\(parent)/\(name)"
                if let id = folder.uuid { folders[id] = path }
                walk(folder.children ?? [], path)
            }
        }
        walk(contents.folders ?? [], "")
        let tags = Dictionary((contents.tags ?? []).compactMap { tag in tag.uuid.flatMap { id in tag.title.map { (id, $0) } } }) { first, _ in first }
        for item in contents.snippets ?? [] {
            if item.dateDeleted != nil { trashed += 1; continue }
            let fragments = item.fragments ?? []
            var snippet = Snippet(title: item.title?.isEmpty == false ? item.title! : "Untitled", tags: Snippet.tags((item.tags ?? []).compactMap { tags[$0] }), parts: fragments.map { fragment in
                // A single part needs no heading, and SnippetsLab calls new ones “Fragment”.
                Snippet.Part(title: fragments.count == 1 ? "" : fragment.title ?? "", note: (fragment.note ?? "").replacing("\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines), language: Self.language(fragment.language ?? ""), code: (fragment.content ?? "").replacing("\r\n", with: "\n"))
            })
            if snippet.parts.isEmpty { snippet.parts = [.init()] }
            snippet.isPinned = item.pinned ?? false
            snippet.created = item.dateCreated.flatMap { try? Date($0, strategy: .iso8601) }
            snippets.append((item.folder.flatMap { folders[$0] } ?? "", snippet))
        }
    }

    /// `PythonLexer` is `python`.
    static func language(_ lexer: String) -> String {
        var name = lexer.lowercased().filter { !$0.isWhitespace && $0 != "`" }
        if name.hasSuffix("lexer") { name.removeLast(5) }
        let known = ["text": "", "plaintext": "", "bashsession": "console", "fishshell": "fish", "nginxconf": "nginx", "basemakefile": "makefile", "transactsql": "tsql", "postgresconsole": "psql", "sqliteconsole": "sqlite", "objectivecpp": "objectivec", "pythonconsole": "python", "powershellsession": "powershell", "docker": "dockerfile", "terraform": "hcl"]
        return known[name] ?? name
    }

    /// Writes everything into a new folder below `folder`. Nothing that is there is touched.
    public func write(to folder: SnippetFolder) throws -> (name: String, count: Int) {
        var name = "SnippetsLab", number = 2
        while FileManager.default.fileExists(atPath: folder.full(name)) { name = "SnippetsLab \(number)"; number += 1 }
        for (path, snippet) in snippets { _ = try folder.add(snippet, in: path.isEmpty ? name : "\(name)/\(path)") }
        return (name, snippets.count)
    }
}
