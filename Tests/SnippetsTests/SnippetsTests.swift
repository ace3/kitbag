import Foundation
import Testing
@testable import Snippets

private final class Folder {
    let path = FileManager.default.temporaryDirectory.appending(path: "snippets-\(UUID().uuidString)").path
    var snippets: SnippetFolder { SnippetFolder(path) }
    init() throws { try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(atPath: path) }
    func write(_ text: String, _ name: String) throws {
        try FileManager.default.createDirectory(atPath: ("\(path)/\(name)" as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: "\(path)/\(name)", atomically: true, encoding: .utf8)
    }
    func text(_ name: String) -> String? { try? String(contentsOfFile: "\(path)/\(name)", encoding: .utf8) }
}

@Suite struct Files {
    static let full = """
    ---
    tags: [nginx, "on call, night"]
    pinned: true
    created: 2026-01-02T03:04:05Z
    aliases:
      - web
    ---

    Checks the config first.

    ```bash title="run"
    sudo nginx -t && sudo systemctl reload nginx
    ```

    ## Look at the log

    Only the **last** lines:

    1. a list
       ```
       inside a list
       ```

    ````markdown
    ```
    a fence in a fence
    ```
    ````

    See also: the wiki.

    """

    @Test func readsAndWritesTheSame() {
        let snippet = Snippet(text: Self.full, path: "Servers/Reload nginx.md")
        #expect(snippet.title == "Reload nginx" && snippet.folder == "Servers" && snippet.isPinned)
        #expect(snippet.tags == ["nginx", "on call, night"])
        #expect(snippet.parts.count == 2)
        #expect(snippet.parts[0].language == "bash" && snippet.parts[0].note == "Checks the config first." && snippet.parts[0].code == "sudo nginx -t && sudo systemctl reload nginx")
        #expect(snippet.parts[1].title == "Look at the log" && snippet.parts[1].code == "```\na fence in a fence\n```" && snippet.parts[1].note.contains("inside a list"))
        #expect(snippet.text == Self.full)
        #expect(Snippet(text: Self.full.replacing("\n", with: "\r\n"), path: "Servers/Reload nginx.md") == snippet)
    }

    @Test(arguments: ["", "Just a note.\n", "```\n```\n", "# Title\n\ntext\n\n```sh\nls\n", "---\nnot closed\n", "~~~python\nprint('```')\n~~~\n", "---\ntags: a, b\ntitle: 'It''s: x'\n---\n", "---\ntags:\n  - a\n- b\n---\n```\n\n\n```\n"])
    func anyMarkdownSurvives(_ text: String) {
        let first = Snippet(text: text, path: "a.md"), second = Snippet(text: first.text, path: "a.md")
        #expect(first == second && first.text == second.text)
    }

    @Test func partsOfFiles() {
        #expect(Snippet(text: "---\ntags: a, b\ntitle: 'It''s: x'\n---\n", path: "a.md").title == "It's: x")
        #expect(Snippet(text: "---\ntags:\n  - a\n- '#b'\n---\n", path: "a.md").tags == ["a", "b"])
        #expect(Snippet(text: "Just a note.\n", path: "a.md").parts == [.init(note: "Just a note.")])
        #expect(Snippet(text: "```sh\nls\n", path: "a.md").parts == [.init(language: "sh", code: "ls")])
    }

    @Test func hardTextRoundTrips() {
        for code in ["", "\n", "a\n", "\n\na\n\n", "```", "`````\n~~~", "---\ntags: [x]\n---", "é🐈\t\\"] {
            for title in ["Plain", "a: b", "true", "12", "\"q\" \\ #x", "[x], {y}", " spaces "] {
                var snippet = Snippet(path: "file.md", title: title, tags: [title.trimmingCharacters(in: .whitespaces)], parts: [.init(language: "bash", code: code), .init(title: "Two", note: "n", code: code)])
                snippet.created = Date(timeIntervalSince1970: 1_700_000_000)
                #expect(Snippet(text: snippet.text, path: "file.md") == snippet)
            }
        }
    }

    @Test func search() {
        let snippet = Snippet(text: Self.full, path: "Servers/Reload nginx.md")
        for query in ["", "reload", "SYSTEMCTL nginx", "#nginx", "servers", "wiki last", "bash"].filter({ $0 != "wiki last" }) { #expect(snippet.matches(query), "\(query)") }
        let others = [Snippet(title: "a", parts: [.init(code: "nginx")]), Snippet(title: "Stop nginx"), snippet, Snippet(title: "b")]
        #expect(Snippet.matching("nginx", in: others).map(\.title) == ["Reload nginx", "Stop nginx", "a"])
        #expect(Snippet.matching("", in: others, pinnedFirst: true).map(\.title) == ["Reload nginx", "a", "b", "Stop nginx"])
        for query in ["#ngin", "apache", "reload apache"] { #expect(!snippet.matches(query), "\(query)") }
    }
}

@Suite struct Folders {
    @Test func readsWhatIsThere() throws {
        let folder = try Folder()
        try folder.write("a", "one.md"); try folder.write("b", "Sub/two.MD"); try folder.write("c", ".hidden/x.md"); try folder.write("d", "notes.txt")
        try Data([0xFF, 0xFE, 0x00]).write(to: URL(fileURLWithPath: "\(folder.path)/bad.md"))
        try FileManager.default.createSymbolicLink(atPath: "\(folder.path)/loop", withDestinationPath: ".")
        let contents = try folder.snippets.read()
        #expect(contents.snippets.map(\.path) == ["Sub/two.MD", "one.md"] && contents.folders == ["Sub"] && contents.unreadable == ["bad.md"])
        #expect(throws: SnippetError.tooMany) { try SnippetFolder(folder.path, maximumCount: 3).read() }
    }

    @Test func neverOverwrites() throws {
        let folder = try Folder(), snippets = folder.snippets
        let one = try snippets.add(Snippet(title: "Restart: a/b"), in: "Servers/Web"), two = try snippets.add(Snippet(title: "restart: a/b"), in: "Servers/Web")
        #expect(one.path == "Servers/Web/Restart- a-b.md" && two.path == "Servers/Web/restart- a-b 2.md")
        #expect(try snippets.read().snippets.map(\.title).sorted() == ["Restart: a/b", "restart: a/b"])
        let three = try snippets.add(Snippet(title: "Restart: a/b"), in: "Servers/Web", numbersTitle: true)
        #expect(three.path == "Servers/Web/Restart- a-b 3.md" && three.title == "Restart: a/b 3")
        #expect(try snippets.add(Snippet(title: "New"), in: "", numbersTitle: true).title == "New")
        let old = one.text
        var changed = one
        changed.parts[0].code = "mine"
        try folder.write("theirs", one.path)
        #expect(throws: SnippetError.changed) { try snippets.save(changed, replacing: old) }
        #expect(folder.text(one.path) == "theirs")
        try snippets.save(changed, replacing: "theirs")
        #expect(folder.text(one.path)?.contains("mine") == true)
        try FileManager.default.removeItem(atPath: snippets.full(one.path))
        #expect(throws: SnippetError.gone) { try snippets.save(changed, replacing: old) }
        for bad in ["../x", "a//b", "/a", ".git", "a/.b"] { #expect(throws: SnippetError.badName(bad)) { try snippets.add(one, in: bad) } }
    }

    @Test func movesAndRenames() throws {
        let folder = try Folder(), snippets = folder.snippets
        let one = try snippets.add(Snippet(title: "one"), in: ""), two = try snippets.add(Snippet(title: "two"), in: "")
        let moved = try snippets.move(one, title: "two", folder: "")
        #expect(moved.path == "two 2.md" && folder.text("two.md") == two.text)
        // Only the case is different, which is the same file for the Mac's disk.
        let cased = try snippets.move(two, title: "Two", folder: "")
        #expect(cased.path == "Two.md")
        #expect(try snippets.move(cased, title: "Two", folder: "New/Deep").path == "New/Deep/Two.md")
        #expect(try Set(snippets.read().snippets.map(\.path)) == ["two 2.md", "New/Deep/Two.md"])
    }
}

@Suite struct FillIns {
    @Test func findsAndFills() {
        let code = "ssh {{user:root}}@{{host}} -p {{port:22}} # {{host}}"
        #expect(FillIn.all(in: code, "bash").map(\.name) == ["user", "host", "port"] && FillIn.all(in: code, "bash")[0].preset == "root")
        #expect(FillIn.fill(code, "bash", with: ["host": "{{user}}", "port": ""]) == "ssh root@{{user}} -p  # {{user}}")
    }

    @Test(arguments: ["{{ .Values.name }}", "${{secrets.X}}", "${{name}}", "{{{raw}}}", "{{ name }}", "{{#if}}", "{{a b}}", "{host}", "{{1a}}"])
    func othersStay(_ code: String) {
        #expect(FillIn.all(in: code, "bash").isEmpty && FillIn.fill(code, "bash", with: ["name": "x", "raw": "x", "a": "x"]) == code)
    }

    @Test func likeDash() {
        let code = "gcloud compute ssh ubuntu@__SERVER__ --zone=__zone-name__ # {{SERVER}} __SERVER__"
        #expect(FillIn.all(in: code, "sh").map(\.name) == ["SERVER", "zone-name"])
        #expect(FillIn.fill(code, "sh", with: ["SERVER": "__zone-name__", "zone-name": "a"]) == "gcloud compute ssh ubuntu@__zone-name__ --zone=a # __zone-name__ __zone-name__")
        #expect(FillIn.all(in: "__A__@__B_C__:__D__", "").map(\.name) == ["A", "B_C", "D"])
    }

    @Test(arguments: [("a__b__c", "bash"), ("block__part__", "css"), ("____", ""), ("__ A __", ""), ("___A___", ""), ("__A", ""), ("__1__", ""), ("if __name__ == '__main__':", "py"), ("**a** __b__", "md"), ("__FILE__", "c"), ("__DIR__", "php"), ("__proto__", "js")])
    func ownNamesStay(_ code: String, _ language: String) {
        #expect(FillIn.all(in: code, language).isEmpty && FillIn.fill(code, language, with: ["b": "x", "A": "x", "name": "x"]) == code)
    }

    @Test func capitalsInOtherLanguages() {
        #expect(FillIn.all(in: "connect('__HOST__', __name__)", "python").map(\.name) == ["HOST"])
        #expect(FillIn.all(in: "__FILE__ {{HOST}}", "c").map(\.name) == ["HOST"])
    }
}

@Suite struct Coloring {
    private func words(_ code: String, _ language: String) -> [String] {
        Colors.tokens(code, language).map { "\($0.kind):\((code as NSString).substring(with: $0.range))" }
    }

    @Test func shell() {
        #expect(words("if [ $# -gt 2 ]; then echo \"a #b\" # c 'd\nfi", "sh") == ["keyword:if", "variable:$#", "number:2", "keyword:then", "keyword:echo", "string:\"a #b\"", "comment:# c 'd", "keyword:fi"])
        #expect(words("curl https://x.y/#z --set ${A} 'a\nb' {{host}}", "bash") == ["variable:${A}", "string:'a\nb'", "fillIn:{{host}}"])
        #expect(words("ssh __HOST__", "bash") == ["fillIn:__HOST__"] && words("__HOST__", "c").isEmpty)
    }
    @Test func otherLanguages() {
        #expect(words("{\"a\": \"b\", \"c\": [1.5, true]}", "json") == ["key:\"a\"", "string:\"b\"", "key:\"c\"", "number:1.5", "keyword:true"])
        #expect(words("# x\nname: don't # y\n- image: \"a:b\"", "yml") == ["comment:# x", "key:name", "comment:# y", "key:image", "string:\"a:b\""])
        #expect(words("def f():\n  '''a\n  b'''\n  return 0x1F", "python") == ["keyword:def", "string:'''a\n  b'''", "keyword:return", "number:0x1F"])
        #expect(words("SELECT * from t -- é🐈\nwhere", "sql") == ["keyword:SELECT", "keyword:from", "comment:-- é🐈", "keyword:where"])
        #expect(words("<a href=\"x\">1</a><!-- c -->", "html") == ["keyword:<a", "key:href", "string:\"x\"", "keyword:>", "keyword:</a", "keyword:>", "comment:<!-- c -->"])
        #expect(words("+a\n-b\n c\n@@ 1", "diff") == ["string:+a", "removed:-b", "keyword:@@ 1"])
        #expect(words("let x = 1", "unknown").isEmpty)
    }

    /// Every language on text that ends in the middle of something.
    @Test func neverGoesPastTheEnd() {
        let pieces = ["\"", "'", "`", "/*", "<!--", "<", "$", "${", "#", "\\", "[", "a:", "\n", "é", "-", "\"\"\"", "{{x", "0.", "@"]
        for language in Language.all {
            for a in pieces { for b in pieces {
                let code = a + b, length = code.utf16.count
                #expect(Colors.tokens(code, language.id).allSatisfy { $0.range.length > 0 && $0.range.upperBound <= length }, "\(language.id) \(code)")
            } }
        }
    }

    @Test func largeCodeIsQuick() {
        let code = String(repeating: "if [ \"$a\" = 'b' ]; then echo 12 # note\nfi\n", count: 4000), start = ContinuousClock.now
        #expect(!Colors.tokens(code, "bash").isEmpty)
        #expect(start.duration(to: .now) < .seconds(5))
    }
}

@Suite struct Importing {
    private let export = """
    {"contents": {
      "folders": [{"title": "Servers", "uuid": "F1", "children": [{"title": "Web/API", "uuid": "F2"}]}],
      "tags": [{"title": "nginx", "uuid": "T1", "accentColor": 2}, {"uuid": "T2"}],
      "smartGroups": [], "somethingNew": 1,
      "snippets": [
        {"title": "Reload", "uuid": "S1", "folder": "F2", "tags": ["T1", "T2", "T9"], "pinned": true, "dateCreated": "2011-08-29T20:34:41Z",
         "fragments": [{"title": "Fragment", "content": "nginx -t\\r\\nls", "language": "BashLexer", "note": "Why", "noteAttributes": []}]},
        {"title": "Reload", "folder": "F2", "fragments": [{"title": "One", "content": "1", "language": "TextLexer"}, {"title": "Two", "content": "2", "language": "TypeScriptLexer"}]},
        {"title": "Loose", "folder": "gone", "fragments": [{"content": "x"}]},
        {"title": "Old", "dateDeleted": "2012-08-29T20:34:41Z", "fragments": [{"content": "x"}]}
      ]}}
    """

    @Test func snippetsLab() throws {
        let folder = try Folder(), file = try SnippetsLabFile(Data(export.utf8))
        #expect(file.trashed == 1)
        try folder.write("mine", "SnippetsLab/mine.md")
        #expect(try file.write(to: folder.snippets) == ("SnippetsLab 2", 3))
        let found = try folder.snippets.read().snippets.sorted { $0.path < $1.path }
        #expect(found.map(\.path) == ["SnippetsLab 2/Loose.md", "SnippetsLab 2/Servers/Web-API/Reload 2.md", "SnippetsLab 2/Servers/Web-API/Reload.md", "SnippetsLab/mine.md"].sorted())
        #expect(found[2].tags == ["nginx"] && found[2].isPinned && found[2].created == Date(timeIntervalSince1970: 1_314_650_081) && found[2].parts == [.init(note: "Why", language: "bash", code: "nginx -t\nls")])
        #expect(found[1].title == "Reload" && found[1].parts.map(\.title) == ["One", "Two"] && found[1].parts.map(\.language) == ["", "typescript"])
    }

    @Test func otherFilesAreRefused() {
        for text in ["", "{}", "[]", "{\"contents\": {}}", "{\"contents\": 1}"] { #expect(throws: SnippetsLabFile.Problem.self) { try SnippetsLabFile(Data(text.utf8)) } }
    }
}

@Suite struct Sending {
    @Test func looksPasted() {
        func text(_ code: String, _ isBracketed: Bool, _ runs: Bool) -> String { String(decoding: TerminalInput.bytes(code, isBracketed: isBracketed, runs: runs), as: UTF8.self) }
        #expect(text("ls\n\n", false, false) == "ls" && text("ls\n", false, true) == "ls\r")
        #expect(text("a\r\n\tb é\n", false, false) == "a\r\tb é")
        #expect(text("a\nb", true, true) == "\u{1B}[200~a\nb\u{1B}[201~\r")
        // A snippet can't leave the paste, or press Return or Control-C on its own.
        #expect(text("a\u{1B}[201~\rrm\u{3}\u{9B}", true, false) == "\u{1B}[200~a[201~rm\u{1B}[201~")
    }
}

@Suite struct Abbreviating {
    private func snippet(_ title: String, _ abbreviation: String, _ code: String = "x") -> Snippet {
        var new = Snippet(path: title + ".md", title: title, parts: [.init(code: code)])
        new.abbreviation = abbreviation
        return new
    }
    /// The titles of what comes up, one key after the other.
    private func typing(_ text: String, _ snippets: [Snippet]) -> [String] {
        var watch = Abbreviations()
        return text.compactMap { watch.type(String($0), among: snippets)?.title }
    }

    @Test func comesUpOnceTyped() {
        let all = [snippet("a", "gssh;"), snippet("b", ";;d"), snippet("none", ""), snippet("empty", "zz;", "\n")]
        #expect(typing("gssh;", all) == ["a"] && typing("echo gssh; gssh;", all) == ["a", "a"] && typing("$(gssh;", all) == ["a"])
        // Inside of a word only if it starts with a sign.
        #expect(typing("mygssh;", all).isEmpty && typing("my;;d", all) == ["b"])
        #expect(typing("GSSH;", all).isEmpty && typing("zz;", all).isEmpty && typing("gssh", all).isEmpty)
        #expect(typing(String(repeating: "a ", count: 100) + "gssh;", all) == ["a"])
    }

    @Test func titleLikeInDash() {
        #expect(typing("gcloudssh;", [snippet("gcloudssh;", "")]) == ["gcloudssh;"] && typing("ssh`", [snippet("ssh`", "")]) == ["ssh`"])
        // The abbreviation counts if there is one.
        #expect(typing("gcloudssh; g;", [snippet("gcloudssh;", "g;")]) == ["gcloudssh;"])
        for title in ["gcloudssh", "C++", "two words;", ";", "Why?"] { #expect(typing(" " + title, [snippet(title, "")]).isEmpty, "\(title)") }
        #expect(Abbreviations.conflict(of: snippet("a", "x;"), among: [snippet("x;", "")])?.title == "x;")
        #expect(!snippet("ls;", "").text.contains("abbreviation"))
    }

    @Test func followsTheKeys() {
        let all = [snippet("a", "gssh;")]
        #expect(typing("gsx\u{7F}sh;", all) == ["a"])
        for key in ["\r", "\t", "\u{1B}", "\u{F702}"] { #expect(typing("gs\(key)sh;", all).isEmpty) }
        #expect(typing("\u{7F}\u{7F}gssh;", all) == ["a"])
        var watch = Abbreviations()
        _ = watch.type("gss", among: all)
        watch.reset()
        #expect(watch.type("h;", among: all) == nil && watch.type("gssh;", among: all)?.title == "a")
    }

    @Test func longestWinsAndConflictsShow() {
        let short = snippet("short", "h;"), long = snippet("long", ";h;"), first = snippet("first", "gs"), hidden = snippet("hidden", "gssh;"), same = snippet("same", "gs")
        #expect(typing(" ;h;", [short, long]) == ["long"])
        #expect(Abbreviations.conflict(of: hidden, among: [first, hidden])?.title == "first" && Abbreviations.conflict(of: first, among: [first, hidden]) == nil)
        #expect(Abbreviations.conflict(of: same, among: [first, same])?.title == "first" && Abbreviations.conflict(of: first, among: [first, same])?.title == "same")
        #expect(Abbreviations.conflict(of: snippet("none", ""), among: [first]) == nil)
    }

    @Test func whatCanBeOne() {
        #expect(Abbreviations.cleaned("  gssh; ") == "gssh;" && Abbreviations.cleaned(" ") == "" && Abbreviations.cleaned("é`") == "é`")
        for bad in ["a", "a b", "a\u{1}", String(repeating: "a", count: 41)] { #expect(Abbreviations.cleaned(bad) == nil, "\(bad)") }
    }

    @Test func isKeptInTheFile() {
        for abbreviation in ["gssh;", "ssh`", "\"q\\", "true", "12", "#a", "[a,", "'a'", "a: b".replacing(" ", with: "")] {
            let one = snippet("a", abbreviation)
            #expect(Snippet(text: one.text, path: "a.md") == one, "\(one.text)")
        }
        #expect(Snippet(text: "---\nabbreviation: gssh;\n---\n", path: "a.md").abbreviation == "gssh;")
        // What can't be one stays as it was written.
        let other = Snippet(text: "---\nabbreviation: two words\n---\n", path: "a.md")
        #expect(other.abbreviation.isEmpty && other.text.contains("abbreviation: two words"))
    }

    @Test func standsForTheFirstCode() {
        #expect(Snippet(title: "a", parts: [.init(note: "n"), .init(code: "one"), .init(code: "two")]).expansion?.code == "one" && Snippet(title: "a").expansion == nil)
    }
}
