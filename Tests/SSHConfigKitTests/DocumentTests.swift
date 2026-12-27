import Foundation
import Testing
@testable import SSHConfigKit

/// Repeatable random numbers, so a failure can be run again.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

let sample = """
Include ~/.ssh/extra.d/*.conf

# free comment

#SCE_GROUP:G1:::alpha

#SCE_GROUP:G2:G1::beta

# about box
Host box
    # inside box
    HostName box.example.com
    user=demo
    Port   2222   # odd port
    #Compression yes
    IdentityFile ~/.ssh/one
    IdentityFile "~/.ssh/key two"
    #SCEGroup G2
    #SCEUnknownThing keepme

Host web *.example.org !bad
\tUser wild

Match host foo user bob
\tPort 99

Host *
\tServerAliveInterval 30

"""

/// The lines that differ, as "-old" and "+new".
func changes(_ a: ConfigDocument, _ b: ConfigDocument) -> [String] {
    ConfigStore.diff("", a, b).lines.map { ($0.kind == .removed ? "-" : "+") + $0.text }
}

@Suite struct RoundTrip {
    @Test(arguments: [
        "", "\n", "\n\n", "Host a", "Host a\n", "Host a\r\n  Port 1\r\n", "Host a\r\n  Port 1\n", "a\rb\n", "\u{FEFF}Host a\n",
        "Host a\n\tUser \"unclosed\n", "=\n", "  \t \n# only\n", "Host\n", "HostName=x\n", "\0\n", sample,
    ])
    func text(_ text: String) {
        #expect(ConfigDocument(text).data == Data(text.utf8))
    }

    @Test func bytesThatAreNotText() {
        let data = Data([0x48, 0xFF, 0xFE, 0x0A, 0xC3, 0x28, 0x0D, 0x0A, 0x80])
        #expect(ConfigDocument(data: data).data == data)
    }

    @Test func randomBytes() {
        var random = SeededRandom(state: 1)
        let alphabet = Array("Host match\n\r\t #=\"'\\*!~/.port1\u{0}é".utf8)
        for _ in 0..<3000 {
            let data = Data((0..<Int.random(in: 0...80, using: &random)).map { _ in alphabet.randomElement(using: &random)! })
            let document = ConfigDocument(data: data)
            #expect(document.data == data)
            // Reading blocks must cope with anything.
            #expect(document.blocks.first?.kind == .global)
        }
    }
}

@Suite struct Editing {
    @Test func changingAValueKeepsTheRestOfTheLine() throws {
        var document = ConfigDocument(sample)
        let before = document
        try document.setOption("port", to: .single("22"), in: document.host("box")!)
        #expect(changes(before, document) == ["-    Port   2222   # odd port", "+    Port   22   # odd port"])
        try document.setOption("User", to: .single("root"), in: document.host("box")!)
        #expect(document.text.contains("    user=root\n"))
    }

    @Test func aNewOptionGoesAfterTheLastOne() throws {
        var document = ConfigDocument(sample)
        let before = document
        try document.setOption("Compression", to: .single("yes"), in: document.host("box")!)
        #expect(changes(before, document) == ["+    Compression yes"])
        try document.addOption("IdentityFile", .single("~/third key"), to: document.host("box")!)
        #expect(document.options(in: document.host("box")!).filter { $0.key == "identityfile" }.map(\.arguments) == [["~/.ssh/one"], ["~/.ssh/key two"], ["~/third key"]])
    }

    @Test func removingAnOption() throws {
        var document = ConfigDocument(sample)
        let before = document
        try document.removeOption("IdentityFile", from: document.host("box")!)
        #expect(changes(before, document) == ["-    IdentityFile ~/.ssh/one", "-    IdentityFile \"~/.ssh/key two\""])
    }

    @Test(arguments: ["x\nProxyCommand evil", "x\r", "a\0b", "", "  "])
    func aValueCannotAddLines(_ value: String) {
        var document = ConfigDocument(sample)
        let before = document
        #expect(throws: ConfigEditError.self) { try document.setOption("User", to: .raw(value), in: document.host("box")!) }
        #expect(throws: ConfigEditError.self) { try document.addHost(["new"], options: [("User", .raw(value))]) }
        #expect(document == before)
    }

    @Test(arguments: ["-oProxyCommand=evil", "a b", "", "a\nb", "a#b", "a\"b"])
    func badHostNames(_ name: String) {
        var document = ConfigDocument(sample)
        #expect(throws: ConfigEditError.self) { try document.addHost([name], options: []) }
        #expect(throws: ConfigEditError.self) { try document.setPatterns([name], of: document.host("box")!) }
        #expect(document == ConfigDocument(sample))
    }

    @Test func anOldBlockIsRefused() throws {
        var document = ConfigDocument(sample)
        let old = document.host("box")!
        try document.setOption("Port", to: .single("1"), in: old)
        #expect(throws: ConfigEditError.staleBlock) { try document.setOption("Port", to: .single("2"), in: old) }
    }

    @Test func quotingSurvivesReadingBack() throws {
        for value in ["plain", "with space", "#hash", "a#b", "quo\"te", "it's", "back\\slash", "tab\tbed", "end\\"] {
            var document = ConfigDocument("Host a\n")
            try document.setOption("IdentityFile", to: .single(value), in: document.host("a")!)
            #expect(document.options(in: document.host("a")!)[0].arguments == [value])
        }
    }

    @Test func proxyCommandIsNotQuoted() throws {
        var document = ConfigDocument("Host a\n")
        let command = "/opt/homebrew/bin/cloudflared access ssh --hostname %h"
        try document.setOption("ProxyCommand", to: .single(command), in: document.host("a")!)
        #expect(document.text == "Host a\n    ProxyCommand \(command)\n")
    }

    @Test func blocksKeepTheirComments() {
        let document = ConfigDocument(sample)
        let box = document.text(of: document.host("box")!)
        #expect(box.hasPrefix("# about box\nHost box\n"))
        #expect(box.hasSuffix("    #SCEUnknownThing keepme\n"))
        #expect(document.blocks.map(\.kind) == [.global, .host, .host, .match, .host])
        #expect(document.blocks[2].aliases == ["web"])
    }

    @Test func removingAHostTakesOnlyThatHost() throws {
        var document = ConfigDocument(sample)
        let before = document, box = document.text(of: document.host("box")!)
        try document.removeBlock(document.host("box")!)
        #expect(document.text == before.text.replacingOccurrences(of: box + "\n", with: ""))
    }

    @Test func movingAHostThereAndBack() throws {
        var document = ConfigDocument("Host a\n  Port 1\n\nHost b\n  Port 2\n\nHost c\n  Port 3\n")
        let before = document
        try document.moveBlock(document.host("a")!, before: nil)
        #expect(document.blocks.flatMap(\.aliases) == ["b", "c", "a"])
        try document.moveBlock(document.host("a")!, before: document.host("b")!)
        #expect(document.blocks.flatMap(\.aliases) == ["a", "b", "c"])
        #expect(document.text.trimmingCharacters(in: .newlines) == before.text.trimmingCharacters(in: .newlines))
    }

    @Test func addingAHostToAFileWithoutAFinalLineBreak() throws {
        var document = ConfigDocument("Host a\n\tPort 1")
        try document.addHost(["b"], options: [("User", .single("me"))])
        #expect(document.text == "Host a\n\tPort 1\n\nHost b\n\tUser me\n")
    }

    @Test func windowsLineEndingsAreKept() throws {
        var document = ConfigDocument("Host a\r\n  Port 1\r\n")
        try document.setOption("User", to: .single("me"), in: document.host("a")!)
        #expect(document.text == "Host a\r\n  Port 1\r\n  User me\r\n")
    }

    @Test func anIncludeGoesAboveEveryHost() throws {
        var document = ConfigDocument("\n#SCE_GROUP:G1:::alpha\n\nHost a\n\tPort 1\n")
        try document.addInclude("~/.ssh/x.d/*.conf")
        #expect(document.text == "Include ~/.ssh/x.d/*.conf\n\n#SCE_GROUP:G1:::alpha\n\nHost a\n\tPort 1\n")
        try document.addInclude("~/.ssh/y")
        #expect(document.blocks[0].scope.compactMap { document.lines[$0].directive?.arguments.first } == ["~/.ssh/x.d/*.conf", "~/.ssh/y"])
    }

    @Test func replacingABlockByHand() throws {
        var document = ConfigDocument(sample)
        try document.replaceBlock(document.host("box")!, with: "Host box\n  Port 5\n")
        #expect(document.host("box").map { document.options(in: $0).count } == 1)
        #expect(throws: ConfigEditError.self) { try document.replaceBlock(document.host("box")!, with: "Host box\nHost sneaky\n") }
        #expect(throws: ConfigEditError.self) { try document.replaceBlock(document.host("box")!, with: "Port 5\n") }
    }

    /// Whatever the file looks like, setting one value changes that line and nothing else.
    @Test func randomEditsTouchOneLine() throws {
        var random = SeededRandom(state: 7)
        for _ in 0..<800 {
            let before = randomConfig(&random)
            guard let block = before.blocks.filter({ $0.kind == .host }).randomElement(using: &random),
                  let option = before.options(in: block).filter({ $0.key != "include" }).randomElement(using: &random) else { continue }
            var after = before
            try after.setValue(.single("changed"), atLine: option.line)
            #expect(after.lines.count == before.lines.count)
            #expect(zip(before.lines, after.lines).filter { $0 != $1 }.count == 1)
            #expect(after.lines[option.line].directive?.arguments == ["changed"])
            #expect(after.lines[option.line].indentation == before.lines[option.line].indentation)
        }
    }

    @Test func randomMovesLoseNothing() throws {
        var random = SeededRandom(state: 11)
        for _ in 0..<800 {
            let before = randomConfig(&random), hosts = before.blocks.filter { $0.kind != .global }
            guard let block = hosts.randomElement(using: &random) else { continue }
            var after = before
            try after.moveBlock(block, before: Bool.random(using: &random) ? hosts.randomElement(using: &random) : nil)
            func content(_ document: ConfigDocument) -> [String] { document.lines.filter { !$0.isBlank }.map(\.text).sorted() }
            #expect(content(before) == content(after))
        }
    }
}

/// A config of ordinary parts in random order and style.
func randomConfig(_ random: inout SeededRandom, names: [String] = ["a", "b", "c", "a*", "*", "!b", "?"]) -> ConfigDocument {
    let ending = Bool.random(using: &random) ? "\n" : ["\n", "\r\n"].randomElement(using: &random)!
    var text = ""
    func option() -> String {
        let indent = ["", " ", "\t", "    "].randomElement(using: &random)!, equals = [" ", "=", " = ", "  "].randomElement(using: &random)!
        let (key, value) = [
            ("Port", "\(Int.random(in: 1...9999, using: &random))"), ("User", ["u1", "\"u2\"", "u3 # note"].randomElement(using: &random)!),
            ("HostName", ["h1.example.com", "h2.example.com"].randomElement(using: &random)!), ("IdentityFile", ["/k/one", "\"/k/two words\""].randomElement(using: &random)!),
            ("ServerAliveInterval", "\(Int.random(in: 1...99, using: &random))"), ("proxycommand", "nc %h %p # part of it"), ("ConnectTimeout", "7"),
        ].randomElement(using: &random)!
        return indent + key + equals + value + ending
    }
    for _ in 0..<Int.random(in: 0...2, using: &random) { text += option() }
    for _ in 0..<Int.random(in: 1...5, using: &random) {
        if Bool.random(using: &random) { text += ending }
        if Bool.random(using: &random) { text += "# above" + ending }
        if Int.random(in: 0..<5, using: &random) == 0 {
            text += ["Match originalhost a", "Match all", "Match host h1.example.com", "Match !originalhost a,b", "Match user u1", "Match originalhost=c"].randomElement(using: &random)! + ending
        } else {
            text += "Host " + (1...Int.random(in: 1...3, using: &random)).map { _ in names.randomElement(using: &random)! }.joined(separator: " ") + ending
        }
        for _ in 0..<Int.random(in: 0...4, using: &random) {
            text += option()
            if Int.random(in: 0..<4, using: &random) == 0 { text += "    # inside" + ending }
        }
    }
    if Bool.random(using: &random) { while text.hasSuffix("\n") || text.hasSuffix("\r\n") { text.removeLast() } }
    return ConfigDocument(text)
}

@Suite struct Groups {
    @Test func reading() {
        let document = ConfigDocument(sample)
        #expect(document.groups.map(\.name) == ["alpha", "beta"])
        #expect(document.groups[1].parentID == "G1")
        #expect(document.groupID(of: document.host("box")!) == "G2")
    }

    @Test func editing() throws {
        var document = ConfigDocument(sample)
        let before = document
        try document.setGroup("G1", of: document.host("box")!)
        #expect(changes(before, document) == ["-    #SCEGroup G2", "+    #SCEGroup G1"])
        try document.setGroup("G2", of: document.host("web")!)
        #expect(document.text.contains("\tUser wild\n\t#SCEGroup G2\n"))
        try document.setGroup(nil, of: document.host("web")!)
        try document.setGroup("G2", of: document.host("box")!)
        #expect(document == before)
        try document.renameGroup("G2", to: "new: name")
        #expect(document.groups[1].name == "new: name")
        #expect(throws: ConfigEditError.self) { try document.renameGroup("G2", to: "x\nHost evil") }
        #expect(throws: ConfigEditError.self) { try document.setGroup("missing", of: document.host("box")!) }
    }

    @Test func removingAGroupMovesItsContentsUp() throws {
        var document = ConfigDocument(sample)
        try document.removeGroup("G2")
        #expect(document.groupID(of: document.host("box")!) == "G1")
        try document.removeGroup("G1")
        #expect(document.groupID(of: document.host("box")!) == nil)
        #expect(document.groups.isEmpty)
        #expect(document.text.contains("#SCEUnknownThing keepme"))
    }

    @Test func theUnknownThirdFieldIsKept() throws {
        var document = ConfigDocument("#SCE_GROUP:G1::odd:name\n")
        try document.renameGroup("G1", to: "other")
        #expect(document.text == "#SCE_GROUP:G1::odd:other\n")
    }
}
