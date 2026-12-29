import AppKit
import Carbon.HIToolbox
import Snippets
import SwiftUI

/// Replaces the abbreviation of a snippet with its code as it is typed: always in Kitbag's own terminals,
/// and in other apps if the user turned that on and macOS allows it.
@Observable
final class Expander {
    @ObservationIgnored weak var model: AppModel?
    /// Whether macOS lets Kitbag see and send keys in other apps.
    private(set) var isAllowed = AXIsProcessTrusted()

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var typed = Abbreviations()
    /// The terminal it was typed in.
    @ObservationIgnored private var terminal: UUID?
    @ObservationIgnored private var hasLoaded = false
    @ObservationIgnored private var ownKeys: Any?
    @ObservationIgnored private var otherKeys: Any?
    @ObservationIgnored private var appChange: NSObjectProtocol?
    @ObservationIgnored private var waiting: Task<Void, Never>?
    @ObservationIgnored private var panel: FillInPanel?
    private static let events: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]

    init(defaults: UserDefaults) { self.defaults = defaults }

    var worksInOtherApps: Bool {
        get {
            access(keyPath: \.worksInOtherApps)
            return defaults.bool(forKey: SettingKey.expandsInOtherApps)
        }
        set {
            withMutation(keyPath: \.worksInOtherApps) { defaults.set(newValue, forKey: SettingKey.expandsInOtherApps) }
            if newValue, !AXIsProcessTrusted() { askForPermission() }
            update()
        }
    }

    func start() {
        ownKeys = NSEvent.addLocalMonitorForEvents(matching: Self.events) { [weak self] event in
            guard let self else { return event }
            return handleOwn(event) ? nil : event
        }
        update()
    }

    /// macOS shows its question only once, then the way to its settings.
    func askForPermission() { _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) }

    /// Starts or ends watching other apps, after a change of the setting or the permission.
    func update() {
        isAllowed = AXIsProcessTrusted()
        waiting?.cancel()
        if let otherKeys { NSEvent.removeMonitor(otherKeys) }
        if let appChange { NSWorkspace.shared.notificationCenter.removeObserver(appChange) }
        (otherKeys, appChange) = (nil, nil)
        typed.reset()
        guard worksInOtherApps else { return }
        guard isAllowed else {
            // macOS doesn't say when the user allows it.
            waiting = Task { [weak self] in
                while !AXIsProcessTrusted() {
                    try? await Task.sleep(for: .seconds(1.5))
                    if Task.isCancelled { return }
                }
                self?.update()
            }
            return
        }
        load()
        otherKeys = NSEvent.addGlobalMonitorForEvents(matching: Self.events) { [weak self] event in
            guard let self else { return }
            // Never while a password is typed.
            guard event.type == .keyDown, !IsSecureEventInputEnabled(), !event.modifierFlags.contains(.command), !event.modifierFlags.contains(.control) else { return typed.reset() }
            typeElsewhere(event.characters ?? "")
        }
        appChange = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.typed.reset() }
        }
    }

    /// Reads the snippets once they are needed, because macOS may ask whether the app may see their folder.
    private func load() {
        guard !hasLoaded else { return }
        hasLoaded = true
        model?.snippets.loadIfNeeded()
    }

    // MARK: In Kitbag

    /// Returns whether the key was used up. Only terminals: the page for snippets is where abbreviations are written.
    private func handleOwn(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, let model, let view = event.window?.firstResponder as? NSView,
              let session = model.terminals.sessions.first(where: { view.isDescendant(of: $0.screen.view) }), session.phase == .running,
              event.modifierFlags.isDisjoint(with: [.command, .control]), !(event.modifierFlags.contains(.option) && defaults.bool(forKey: SettingKey.terminalOptionIsMeta)),
              (view as? NSTextInputClient)?.hasMarkedText() != true, !session.screen.isAskingForPassword
        else { typed.reset(); return false }
        load()
        if terminal != session.id { typed.reset(); terminal = session.id }
        guard let snippet = typed.type(event.characters ?? "", among: model.snippets.snippets), let part = snippet.expansion else { return false }
        // The last key never gets there.
        session.screen.erase(snippet.abbreviation.count - 1)
        model.insert(.init(title: snippet.title, code: part.code, language: part.language, session: session.id), in: session)
        return true
    }

    // MARK: In other apps

    /// What a key typed in the app in front.
    func typeElsewhere(_ characters: String) {
        guard let model, let snippet = typed.type(characters, among: model.snippets.snippets), let part = snippet.expansion else { return }
        let app = NSWorkspace.shared.frontmostApplication
        KeySender.erase(snippet.abbreviation.count)
        guard !FillIn.all(in: part.code, part.language).isEmpty else { return KeySender.paste(TerminalInput.visible(part.code)) }
        panel?.close()
        let new = FillInPanel(title: snippet.title, code: part.code, language: part.language) { code in
            Task {
                // The keys go back to the other app once the panel is gone.
                if let app, !app.isActive { app.activate() }
                try? await Task.sleep(for: .milliseconds(200))
                KeySender.paste(TerminalInput.visible(code))
            }
        }
        panel = new
        new.makeKeyAndOrderFront(nil)
    }
}

/// Types in the app in front, as if from the keyboard.
private enum KeySender {
    /// What was copied before, until it is put back.
    private static var saved: [NSPasteboardItem]?
    private static var restoring: Task<Void, Never>?

    static func erase(_ count: Int) { for _ in 0..<count { press(CGKeyCode(kVK_Delete)) } }

    /// Pasted, because typing several lines would press Return in between, and editors add brackets of their own.
    static func paste(_ text: String) {
        #if DEBUG
        if let record = Expander.record { return record("paste \(text)") }
        #endif
        let pasteboard = NSPasteboard.general
        restoring?.cancel()
        let old = saved ?? (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
            return copy
        }
        saved = old
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        // Asks clipboard managers to leave it out. See nspasteboard.org.
        item.setString("", forType: .init("org.nspasteboard.TransientType"))
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        let count = pasteboard.changeCount
        press(pasteKey, .maskCommand)
        restoring = Task {
            // The other app reads it in its own time.
            try? await Task.sleep(for: .seconds(1))
            if Task.isCancelled { return }
            saved = nil
            guard pasteboard.changeCount == count else { return }
            pasteboard.clearContents()
            if !old.isEmpty { pasteboard.writeObjects(old) }
        }
    }

    private static func press(_ key: CGKeyCode, _ flags: CGEventFlags = []) {
        #if DEBUG
        if let record = Expander.record { return record("key \(key)") }
        #endif
        // Not mixed with keys that are still held down.
        let source = CGEventSource(stateID: .privateState)
        for isDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: isDown)
            event?.flags = flags
            event?.post(tap: .cgSessionEventTap)
        }
    }

    /// The key for V, which isn't at the same place on every keyboard.
    private static var pasteKey: CGKeyCode {
        let usual = CGKeyCode(kVK_ANSI_V)
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(), let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return usual }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return usual }
            func types(_ code: CGKeyCode) -> Bool {
                var dead: UInt32 = 0, length = 0, characters = [UniChar](repeating: 0, count: 4)
                let result = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), UInt32(cmdKey >> 8), UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, characters.count, &length, &characters)
                return result == noErr && length == 1 && characters[0] == 0x76
            }
            return types(usual) ? usual : (0..<128).first(where: types) ?? usual
        }
    }
}

#if DEBUG
extension Expander {
    /// Tests look at the keys instead of pressing them.
    static var record: ((String) -> Void)?
}
#endif

// MARK: Filling in

/// Asks for the parts that change, over the app where the abbreviation was typed.
final class FillInPanel: NSPanel {
    init(title: String, code: String, language: String, insert: @escaping (String) -> Void) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 460, height: 200), styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: true)
        self.title = title
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        let view = FillInView(title: title, code: code, language: language) { [weak self] filled in
            self?.close()
            if let filled { insert(filled) }
        }
        contentViewController = NSHostingController(rootView: view.modifier(Themed()))
        center()
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { close() }

    /// The menus belong to the main window.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.modifierFlags.contains(.command) else { return super.performKeyEquivalent(with: event) }
        let action: Selector? = switch event.charactersIgnoringModifiers?.lowercased() {
        case "x": #selector(NSText.cut(_:))
        case "c": #selector(NSText.copy(_:))
        case "v": #selector(NSText.paste(_:))
        case "a": #selector(NSText.selectAll(_:))
        case "z": event.modifierFlags.contains(.shift) ? Selector(("redo:")) : Selector(("undo:"))
        case "w": #selector(NSWindow.performClose(_:))
        default: nil
        }
        if let action { NSApp.sendAction(action, to: nil, from: self) }
        return true
    }
}

private struct FillInView: View {
    let title: String
    let code: String
    let language: String
    /// `nil` to leave it.
    let finish: (String?) -> Void
    @ViewState private var typed: [String: String] = [:]
    @FocusState private var focused: String?

    var body: some View {
        let fillIns = FillIn.all(in: code, language), filled = FillIn.fill(code, language, with: typed)
        let empty = fillIns.contains { (typed[$0.name] ?? $0.preset).isEmpty }
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.title3.weight(.semibold)).lineLimit(1)
            GlassGroup {
                VStack(spacing: 0) {
                    ForEach(fillIns) { fillIn in
                        FillInRow(name: fillIn.name, value: Binding { typed[fillIn.name] ?? fillIn.preset } set: { typed[fillIn.name] = $0 }, isLast: fillIn.id == fillIns.last?.id)
                            .focused($focused, equals: fillIn.name)
                    }
                }
            }
            CodePreview(text: TerminalInput.visible(filled), label: "What is inserted")
            HStack {
                if empty { Text("Empty parts are left out.").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Cancel") { finish(nil) }.keyboardShortcut(.cancelAction)
                // Fills in again: the shortcut can keep the action from before the typing.
                Button("Insert") { finish(FillIn.fill(code, language, with: typed)) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
        .background(.regularMaterial)
        .onAppear { focused = fillIns.first?.name }
    }
}

/// One part that changes, with its value.
struct FillInRow: View {
    let name: String
    @Binding var value: String
    let isLast: Bool

    var body: some View {
        HStack {
            Text(name)
            TextField(name, text: $value, prompt: Text("Value")).textFieldStyle(.plain).multilineTextAlignment(.trailing).labelsHidden().autocorrectionDisabled().accessibilityLabel(name)
        }
        .optionRow(isLast: isLast)
    }
}

/// The code with everything filled in.
struct CodePreview: View {
    let text: String
    let label: String

    var body: some View {
        GlassGroup {
            ScrollView {
                Text(text).font(.callout.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            .frame(height: min(max(CGFloat(text.utf8.count { $0 == 0x0A } + 1) * 16 + 24, 60), 260))
            .accessibilityLabel(label)
        }
    }
}

// MARK: Settings

struct SnippetSettings: View {
    let expander: Expander

    var body: some View {
        Form {
            Section {
                Toggle("Expand abbreviations in other apps", isOn: Binding { expander.worksInOtherApps } set: { expander.worksInOtherApps = $0 })
                if expander.worksInOtherApps, !expander.isAllowed {
                    HStack(alignment: .firstTextBaseline) {
                        Label("Turn on Kitbag under Privacy & Security › Accessibility. If it is on there already, remove it with the minus button and add it again: macOS asks for that after an update of Kitbag.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Open Settings") { URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility").map { _ = NSWorkspace.shared.open($0) } }
                    }
                    .font(.callout)
                }
            } header: { Text("Abbreviations") } footer: {
                Text("Give a snippet an abbreviation on the Snippets page. Typing it in a terminal in Kitbag puts the code in its place. For other apps, macOS has to let Kitbag see what you type. It looks only at the last \(Abbreviations.lengths.upperBound + 1) characters, keeps them in memory, and sees nothing in password fields. While this is on, Kitbag stays in the menu bar when you close its window.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { expander.update() }
    }
}
