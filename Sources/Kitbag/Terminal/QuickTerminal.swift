import AppKit
import SwiftUI

/// The terminal over every app, and the shortcut that opens it.
@Observable
final class QuickTerminal {
    @ObservationIgnored weak var model: AppModel?
    let shortcut: GlobalShortcut
    @ObservationIgnored private var panel: QuickTerminalPanel?

    init(defaults: UserDefaults) {
        shortcut = GlobalShortcut(id: 2, key: SettingKey.terminalShortcut, defaults: defaults)
        shortcut.action = { [weak self] in self?.toggle() }
    }

    var isVisible: Bool { panel?.isVisible == true }
    var window: NSWindow? { isVisible ? panel : nil }

    func toggle() {
        // From another window it takes the keys, even if it is open there somewhere.
        if let panel, panel.isVisible, panel.isKeyWindow { hide() } else { show() }
    }

    func show() {
        guard let model else { return }
        // Comes back here once the shell runs.
        guard let session = model.terminals.quick.selected else { return model.openLocalTerminal(folder: model.home, at: .newTab(isQuick: true)) }
        let panel = panel ?? QuickTerminalPanel(model: model)
        self.panel = panel
        if !panel.isVisible { panel.place() }
        panel.makeKeyAndOrderFront(nil)
        Task { session.screen.focus() }
    }

    /// What runs in it goes on.
    func hide() { panel?.orderOut(nil) }
}

final class QuickTerminalPanel: NSPanel, NSWindowDelegate {
    private let model: AppModel
    private var group: TerminalGroup { model.terminals.quick }
    private static let heights = 0.2...1.0

    init(model: AppModel) {
        self.model = model
        super.init(contentRect: NSRect(x: 0, y: 0, width: 900, height: 400), styleMask: [.borderless, .resizable, .nonactivatingPanel], backing: .buffered, defer: true)
        title = "Terminal"
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovable = false
        hasShadow = true
        level = .floating
        // On the screen the user is on, also over an app in full screen.
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        contentMinSize = NSSize(width: 400, height: 160)
        let hosting = NSHostingController(rootView: QuickTerminalView(model: model).modifier(Themed()))
        hosting.sizingOptions = []
        contentViewController = hosting
        delegate = self
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Along the top of the screen with the pointer, as high as the user left it.
    func place() {
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }) ?? .main else { return }
        let area = screen.visibleFrame, saved = model.defaults.double(forKey: SettingKey.terminalWindowHeight)
        let height = max((area.height * (saved == 0 ? 0.45 : saved.clamped(to: Self.heights))).rounded(), contentMinSize.height)
        setFrame(NSRect(x: area.minX, y: area.maxY - height, width: area.width, height: height), display: true)
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard let area = screen?.visibleFrame, area.height > 0 else { return }
        model.defaults.set((frame.height / area.height).clamped(to: Self.heights), forKey: SettingKey.terminalWindowHeight)
    }

    func windowDidResignKey(_ notification: Notification) {
        Task {
            // Its own questions and lists take the keys too.
            try? await Task.sleep(for: .milliseconds(50))
            guard isVisible, !isKeyWindow, attachedSheet == nil, childWindows?.contains(where: \.isVisible) != true, model.defaults.bool(forKey: SettingKey.terminalWindowHides) else { return }
            orderOut(nil)
        }
    }

    /// The menus belong to the main window: ⌘W would close a terminal there.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.modifierFlags.contains(.command) else { return super.performKeyEquivalent(with: event) }
        if contentView?.performKeyEquivalent(with: event) == true { return true }
        let flags = event.modifierFlags.intersection([.shift, .option, .control]), screen = group.selected?.screen
        switch (event.charactersIgnoringModifiers?.lowercased(), flags) {
        case ("q", []), (",", []), ("h", _): return super.performKeyEquivalent(with: event)
        case ("c", []): NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self)
        case ("v", []): NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self)
        case ("x", []): NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self)
        case ("a", []): NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self)
        case ("t", []): model.openSameTerminal(in: group)
        case ("t", .option): model.openLocalTerminal(at: .newTab(isQuick: true))
        case ("d", []): model.splitTerminal(.across, in: group)
        case ("d", .shift): model.splitTerminal(.down, in: group)
        case ("w", []): if let session = group.selected { model.terminals.close(session) }
        case ("f", []): screen?.find(.showFindInterface)
        case ("g", []): screen?.find(.nextMatch)
        case ("g", .shift): screen?.find(.previousMatch)
        case ("k", .shift): if group.selected?.phase == .running { group.isPickingSnippet = true }
        case (".", .control): if let session = group.selected { model.terminals.disconnect(session) }
        case ("+", _), ("=", _): model.terminals.changeSize(by: 1)
        case ("-", _): model.terminals.changeSize(by: -1)
        case ("]", []): group.selectAdjacentPane(1)
        case ("[", []): group.selectAdjacentPane(-1)
        case ("]", .shift), ("}", _): group.selectAdjacentTab(1)
        case ("[", .shift), ("{", _): group.selectAdjacentTab(-1)
        case ("\u{F702}", .control): group.selectPane(.left)
        case ("\u{F703}", .control): group.selectPane(.right)
        case ("\u{F700}", .control): group.selectPane(.up)
        case ("\u{F701}", .control): group.selectPane(.down)
        // Nothing, rather than something in a window that isn't in front.
        default: break
        }
        return true
    }
}

private struct QuickTerminalView: View {
    let model: AppModel

    var body: some View {
        TerminalTabs(model: model, group: model.terminals.quick)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
            .overlay(alignment: .bottom) { Rectangle().fill(.separator).frame(height: 1).allowsHitTesting(false) }
    }
}

/// Settings for the shortcut.
struct QuickTerminalSettings: View {
    let quick: QuickTerminal
    @AppStorage(SettingKey.terminalWindowHides) private var hides = true

    var body: some View {
        Section {
            LabeledContent("Shortcut") { HotKeyField(shortcut: quick.shortcut) }
            if let problem = quick.shortcut.problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            Toggle("Hide it when you go to another window", isOn: $hides)
        } header: { Text("Terminal window over any app") } footer: {
            Text("Comes down from the top of the screen, and hides again with the same keys. What runs in it goes on. While a shortcut is set, Kitbag stays in the menu bar when you close its window.").font(.caption).foregroundStyle(.secondary)
        }
    }
}
