import Foundation

/// What the colors need to know about a language.
public struct Language: Sendable, Identifiable {
    enum Style { case code, markup, diff, keys, json, markdown }
    /// As Markdown names it.
    public let id: String
    public let name: String
    let aliases: [String]
    var style = Style.code
    var comments: [String] = []
    var blocks: [(open: String, close: String)] = []
    var quotes = "\"'"
    /// Strings that go over several lines.
    var longQuotes: [String] = []
    var keywords: Set<String> = []
    var ignoresCase = false
    /// `$name`
    var hasVariables = false

    public static let all: [Language] = {
        func words(_ text: String) -> Set<String> { Set(text.split(separator: " ").map(String.init)) }
        let c: [(String, String)] = [("/*", "*/")]
        return [
            Language(id: "bash", name: "Shell", aliases: ["sh", "zsh", "shell", "console", "ksh"], comments: ["#"], longQuotes: ["\"", "'"], keywords: words("if then else elif fi for while until do done case esac in function select return exit break continue local export readonly declare unset shift source alias set trap eval exec echo printf read cd test sudo"), hasVariables: true),
            Language(id: "c", name: "C", aliases: ["h"], comments: ["//"], blocks: c, keywords: words("auto break case char const continue default do double else enum extern float for goto if inline int long register return short signed sizeof static struct switch typedef union unsigned void volatile while bool true false NULL #include #define #ifdef #ifndef #endif #if #else")),
            Language(id: "cpp", name: "C++", aliases: ["c++", "cc", "hpp", "cxx"], comments: ["//"], blocks: c, keywords: words("auto bool break case catch char class const constexpr continue default delete do double else enum explicit export extern false final float for friend if inline int long mutable namespace new noexcept nullptr operator override private protected public return short signed sizeof static struct switch template this throw true try typedef typename union unsigned using virtual void volatile while #include #define #ifdef #ifndef #endif #if #else")),
            Language(id: "csharp", name: "C#", aliases: ["cs", "c#"], comments: ["//"], blocks: c, keywords: words("abstract as async await base bool break byte case catch char class const continue decimal default delegate do double else enum event false finally float for foreach get if in int interface internal is lock long namespace new null object out override params private protected public readonly record ref return sealed set static string struct switch this throw true try typeof using var virtual void while yield")),
            Language(id: "css", name: "CSS", aliases: ["scss", "less", "sass"], comments: ["//"], blocks: c, keywords: words("@media @import @font-face @keyframes @supports @include @mixin @use important inherit initial none auto")),
            Language(id: "diff", name: "Diff", aliases: ["patch"], style: .diff),
            Language(id: "dockerfile", name: "Dockerfile", aliases: ["docker"], comments: ["#"], keywords: words("FROM RUN CMD LABEL EXPOSE ENV ADD COPY ENTRYPOINT VOLUME USER WORKDIR ARG ONBUILD STOPSIGNAL HEALTHCHECK SHELL AS"), hasVariables: true),
            Language(id: "go", name: "Go", aliases: ["golang"], comments: ["//"], blocks: c, longQuotes: ["`"], keywords: words("break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var nil true false iota string int int64 bool byte error any")),
            Language(id: "graphql", name: "GraphQL", aliases: ["gql"], comments: ["#"], longQuotes: ["\"\"\""], keywords: words("query mutation subscription fragment on type input enum interface union scalar schema directive extend implements true false null"), hasVariables: true),
            Language(id: "hcl", name: "Terraform", aliases: ["terraform", "tf"], comments: ["#", "//"], blocks: c, keywords: words("resource data variable output module provider terraform locals for_each count depends_on lifecycle dynamic for in if true false null")),
            Language(id: "html", name: "HTML", aliases: ["htm", "vue", "svelte"], style: .markup),
            Language(id: "ini", name: "INI", aliases: ["conf", "cfg", "properties", "env", "dotenv"], style: .keys, comments: ["#", ";"], keywords: words("true false yes no on off")),
            Language(id: "java", name: "Java", aliases: [], comments: ["//"], blocks: c, longQuotes: ["\"\"\""], keywords: words("abstract boolean break byte case catch char class const continue default do double else enum extends false final finally float for if implements import instanceof int interface long native new null package private protected public record return short static super switch synchronized this throw throws transient true try var void volatile while")),
            Language(id: "javascript", name: "JavaScript", aliases: ["js", "jsx", "mjs", "node"], comments: ["//"], blocks: c, longQuotes: ["`"], keywords: words("async await break case catch class const continue debugger default delete do else export extends false finally for from function if import in instanceof let new null of return static super switch this throw true try typeof undefined var void while yield")),
            Language(id: "json", name: "JSON", aliases: ["jsonc", "json5"], style: .json, comments: ["//"], blocks: c, quotes: "\"", keywords: words("true false null")),
            Language(id: "kotlin", name: "Kotlin", aliases: ["kt", "kts"], comments: ["//"], blocks: c, longQuotes: ["\"\"\""], keywords: words("abstract as break by class companion const constructor continue data do else enum false final for fun if import in init interface internal is lateinit null object open override package private protected public return sealed super suspend this throw true try typealias val var when while")),
            Language(id: "lua", name: "Lua", aliases: [], comments: ["--"], blocks: [("--[[", "]]")], keywords: words("and break do else elseif end false for function goto if in local nil not or repeat return then true until while")),
            Language(id: "makefile", name: "Makefile", aliases: ["make", "mk"], comments: ["#"], keywords: words("ifeq ifneq ifdef ifndef else endif include define endef export .PHONY"), hasVariables: true),
            Language(id: "markdown", name: "Markdown", aliases: ["md"], style: .markdown),
            Language(id: "nginx", name: "nginx", aliases: ["nginxconf"], comments: ["#"], keywords: words("server location upstream http events listen server_name root index proxy_pass proxy_set_header return rewrite try_files include if set ssl_certificate ssl_certificate_key add_header alias deny allow on off default_server"), hasVariables: true),
            Language(id: "objectivec", name: "Objective-C", aliases: ["objc", "obj-c", "m"], comments: ["//"], blocks: c, keywords: words("@interface @implementation @end @property @protocol @selector @import @class BOOL YES NO nil self super id void int char const static return if else for while do switch case break continue #import #define")),
            Language(id: "perl", name: "Perl", aliases: ["pl"], comments: ["#"], keywords: words("my our local sub use package if elsif else unless while until for foreach return last next redo print die undef and or not eq ne"), hasVariables: true),
            Language(id: "php", name: "PHP", aliases: [], comments: ["//", "#"], blocks: c, keywords: words("abstract array as break case catch class const continue declare default do echo else elseif extends false final finally fn for foreach function global if implements interface match namespace new null private protected public readonly require require_once return static switch this throw trait true try use var while yield <?php ?>"), hasVariables: true),
            Language(id: "powershell", name: "PowerShell", aliases: ["ps1", "pwsh"], comments: ["#"], blocks: [("<#", "#>")], keywords: words("begin break catch continue do else elseif end exit filter finally for foreach function if in param process return switch throw trap try until while"), ignoresCase: true, hasVariables: true),
            Language(id: "python", name: "Python", aliases: ["py", "python3"], comments: ["#"], longQuotes: ["\"\"\"", "'''"], keywords: words("and as assert async await break class continue def del elif else except False finally for from global if import in is lambda None nonlocal not or pass raise return self True try while with yield match case")),
            Language(id: "ruby", name: "Ruby", aliases: ["rb"], comments: ["#"], keywords: words("alias and begin break case class def do else elsif end ensure false for if in module next nil not or redo rescue retry return self super then true undef unless until when while yield require puts")),
            Language(id: "rust", name: "Rust", aliases: ["rs"], comments: ["//"], blocks: c, quotes: "\"", keywords: words("as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while")),
            Language(id: "sql", name: "SQL", aliases: ["mysql", "postgresql", "postgres", "psql", "sqlite", "tsql", "plpgsql"], comments: ["--"], blocks: c, keywords: words("add all alter and as asc begin between by case check column commit constraint create cross database default delete desc distinct drop else end exists explain false foreign from full function grant group having if in index inner insert into is join key left like limit not null offset on or order outer primary references returning right rollback select set table then true truncate union unique update use using values view when where with"), ignoresCase: true),
            Language(id: "swift", name: "Swift", aliases: [], comments: ["//"], blocks: c, quotes: "\"", longQuotes: ["\"\"\""], keywords: words("actor any as associatedtype async await break case catch class continue default defer deinit do else enum extension fallthrough false fileprivate for func guard if import in init inout internal is let mutating nil nonisolated open operator override private protocol public repeat rethrows return self Self some static struct subscript super switch throw throws true try typealias var weak where while")),
            Language(id: "toml", name: "TOML", aliases: [], style: .keys, comments: ["#"], longQuotes: ["\"\"\"", "'''"], keywords: words("true false")),
            Language(id: "typescript", name: "TypeScript", aliases: ["ts", "tsx"], comments: ["//"], blocks: c, longQuotes: ["`"], keywords: words("abstract any as async await boolean break case catch class const continue declare default delete do else enum export extends false finally for from function if implements import in instanceof interface keyof let namespace never new null number of private protected public readonly return satisfies static string super switch this throw true try type typeof undefined unknown var void while yield")),
            Language(id: "xml", name: "XML", aliases: ["svg", "plist", "xsd"], style: .markup),
            Language(id: "yaml", name: "YAML", aliases: ["yml"], style: .keys, comments: ["#"], keywords: words("true false null yes no on off")),
        ]
    }()

    private static let byName: [String: Language] = Dictionary(all.flatMap { language in ([language.id] + language.aliases).map { ($0, language) } }) { first, _ in first }

    /// `nil` for one without colors.
    public static func named(_ name: String) -> Language? { byName[name.lowercased()] }
}
