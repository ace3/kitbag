import AppKit
import Snippets
import SwiftTerm

/// A terminal running one program. The only file that knows SwiftTerm, so another terminal could take its place.
final class TerminalScreen {
    var view: NSView { terminal }
    /// With the exit code, or `nil` if a signal ended the program.
    var onEnd: (Int32?) -> Void = { _ in }
    var onTitle: (String) -> Void = { _ in }
    /// A program asks to show a notification, with a title that may be empty.
    var onNotice: (_ title: String, _ text: String) -> Void = { _, _ in }

    private let terminal: LocalProcessTerminalView
    private let link: TerminalLink
    private let process = TerminalProcess()

    init() {
        terminal = LocalProcessTerminalView(frame: CGRect(x: 0, y: 0, width: 800, height: 500))
        link = TerminalLink(terminal)
        // Replaces the view as its own delegate, which would let a server read the clipboard.
        terminal.terminalDelegate = link
        terminal.processDelegate = process
        // The files that a server names are not on this Mac.
        terminal.resolvesLinksAgainstShellDirectory = false
        // Yellow or white text would vanish on a light background.
        terminal.minimumContrastRatio = 3
        process.onEnd = { [weak self] in self?.onEnd($0) }
        link.onTitle = { [weak self] in self?.onTitle($0) }
        link.onNotice = { [weak self] in self?.onNotice($0, $1) }
        applySettings()
    }

    func applySettings() {
        let font = TerminalSettings.font
        if terminal.font != font { terminal.font = font }
        terminal.optionAsMetaKey = UserDefaults.standard.bool(forKey: SettingKey.terminalOptionIsMeta)
    }

    /// `name` is what the program sees as its own.
    func start(_ arguments: [String], name: String? = nil, environment: [String: String], folder: String) {
        terminal.startProcess(executable: arguments[0], args: Array(arguments.dropFirst()), environment: environment.map { "\($0.key)=\($0.value)" }, execName: name, currentDirectory: folder)
    }

    /// The folder its program is in.
    var folder: String? { ProcessFacts.folder(of: terminal.process.shellPid) }

    /// The program that a shell runs right now. `nil` while it waits at its prompt.
    var runningProgram: String? {
        let shell = terminal.process.shellPid, front = tcgetpgrp(terminal.process.childfd)
        guard shell > 0, front > 0, front != shell else { return nil }
        return ProcessFacts.name(of: front) ?? "A program"
    }

    func stop() {
        // What closing a terminal means to programs. A shell at its prompt ignores being asked to terminate.
        let shell = terminal.process.shellPid, front = tcgetpgrp(terminal.process.childfd)
        if shell > 0 {
            if front > 0, front != shell { kill(-front, SIGHUP) }
            kill(shell, SIGHUP)
        }
        terminal.terminate()
        _ = terminal.updateUiClosed()
    }

    /// Ends the program in front and keeps the terminal: a shell goes back to its prompt. A connection has no shell on this Mac behind it, so it ends.
    func endProgram() {
        guard let process = terminal.process, process.running else { return }
        let shell = process.shellPid, front = tcgetpgrp(process.childfd), group = front > 0 ? front : shell
        guard shell > 0 else { return }
        kill(-group, SIGHUP)
        // ssh may be stuck where it doesn't listen, and a program can choose not to.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            guard process.running, process.shellPid == shell, tcgetpgrp(process.childfd) == group else { return }
            kill(-group, SIGKILL)
        }
    }

    /// With the colors as they are now, because SwiftTerm keeps those of the look it started in.
    func applyColors(_ look: NSAppearance) {
        look.performAsCurrentDrawingAppearance {
            func fixed(_ color: NSColor) -> NSColor { color.usingColorSpace(.sRGB) ?? color }
            terminal.nativeForegroundColor = fixed(.textColor)
            terminal.nativeBackgroundColor = fixed(.textBackgroundColor)
            terminal.caretColor = fixed(.controlAccentColor)
            terminal.selectedTextBackgroundColor = fixed(.selectedTextBackgroundColor)
        }
    }

    /// Whether the program in it takes a paste as one piece. A shell without that runs each line as it arrives.
    var waitsWithPastes: Bool { terminal.terminalStateSnapshot().bracketedPasteMode }

    func insert(_ code: String, runs: Bool) { terminal.send(TerminalInput.bytes(code, isBracketed: waitsWithPastes, runs: runs)) }

    /// Takes back characters that were just typed.
    func erase(_ count: Int) { terminal.send([UInt8](repeating: 0x7F, count: count)) }

    /// A program on this Mac reads a line without showing it. What a server asks for can't be told apart.
    var isAskingForPassword: Bool {
        var settings = termios()
        guard tcgetattr(terminal.process.childfd, &settings) == 0 else { return false }
        return settings.c_lflag & tcflag_t(ICANON) != 0 && settings.c_lflag & tcflag_t(ECHO) == 0
    }

    func focus() { terminal.window?.makeFirstResponder(terminal) }

    func find(_ action: NSTextFinder.Action) {
        let item = NSMenuItem()
        item.tag = action.rawValue
        terminal.performTextFinderAction(item)
    }

    #if DEBUG
    var text: String { String(decoding: terminal.getBufferAsData(), as: UTF8.self) }
    #endif
}

/// Decides what the server may do outside of the terminal.
private final class TerminalLink: TerminalViewDelegate {
    private unowned let view: LocalProcessTerminalView
    var onTitle: (String) -> Void = { _ in }
    var onNotice: (String, String) -> Void = { _, _ in }

    init(_ view: LocalProcessTerminalView) { self.view = view }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) { view.sizeChanged(source: source, newCols: newCols, newRows: newRows) }
    func send(source: TerminalView, data: ArraySlice<UInt8>) { view.send(source: source, data: data) }
    func setTerminalTitle(source: TerminalView, title: String) { onTitle(title) }
    func notification(source: TerminalView, title: String, body: String) { onNotice(title, body) }
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

    /// tmux and editors use this to copy.
    func clipboardCopy(source: TerminalView, content: Data) {
        guard UserDefaults.standard.bool(forKey: SettingKey.terminalServersCopy), let text = String(data: content, encoding: .utf8), !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Never: it may hold a password.
    func clipboardRead(source: TerminalView) -> Data? { nil }
    func kittyClipboardCapabilities(source: TerminalView) -> KittyClipboardCapabilities { [] }

    /// Only web pages. Other links could open an app or a file on this Mac.
    func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {
        guard let scheme = URL(string: request.link)?.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return }
        request.openDefault()
    }
}

private final class TerminalProcess: LocalProcessTerminalViewDelegate {
    var onEnd: (Int32?) -> Void = { _ in }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func processTerminated(source: TerminalView, exitCode: Int32?) { onEnd(exitCode) }
    func processFailedToStart(source: TerminalView, error: LocalProcessError) { onEnd(nil) }
}

enum TerminalSettings {
    static let sizes = 8.0...32.0

    static var size: Double { UserDefaults.standard.double(forKey: SettingKey.terminalFontSize).clamped(to: sizes) }

    static var font: NSFont {
        let name = UserDefaults.standard.string(forKey: SettingKey.terminalFont) ?? ""
        return (name.isEmpty ? nil : NSFontManager.shared.font(withFamily: name, traits: .fixedPitchFontMask, weight: 5, size: size) ?? NSFont(name: name, size: size))
            ?? .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    static var families: [String] {
        let names = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
        return Set(names.compactMap { NSFont(name: $0, size: 12)?.familyName }.filter { !$0.hasPrefix(".") }).sorted()
    }
}
