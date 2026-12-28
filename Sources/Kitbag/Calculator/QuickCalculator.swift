import AppKit
import SwiftUI

/// The small window over every app, and the shortcut that opens it.
@Observable
final class QuickCalculator {
    /// Why the shortcut doesn't work.
    private(set) var problem: String?
    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var panel: CalculatorPanel?
    @ObservationIgnored private lazy var center = HotKeyCenter { [weak self] in self?.toggle() }

    init(defaults: UserDefaults) { self.defaults = defaults }

    var hotKey: HotKey? {
        get {
            access(keyPath: \.hotKey)
            return defaults.string(forKey: SettingKey.calculatorShortcut).flatMap(HotKey.init(saved:))
        }
        set {
            withMutation(keyPath: \.hotKey) { defaults.set(newValue?.saved, forKey: SettingKey.calculatorShortcut) }
            start()
        }
    }

    func start() {
        let key = hotKey
        problem = center.use(key) ? nil : "macOS doesn’t allow \(key?.text ?? "it"). Another app may use it already."
    }

    /// While new keys are being typed, the old ones must reach the settings.
    func pause() { _ = center.use(nil) }

    func toggle() {
        // From another app it comes to the front, even if it is open there somewhere.
        if let panel, panel.isVisible, panel.isKeyWindow { panel.close() } else { show() }
    }

    func show() {
        guard let model else { return }
        let panel = panel ?? CalculatorPanel(model: model)
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    func close() { panel?.close() }
}

final class CalculatorPanel: NSPanel {
    private let model: AppModel

    init(model: AppModel) {
        self.model = model
        super.init(contentRect: NSRect(x: 0, y: 0, width: 440, height: 300), styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: true)
        title = "Calculator"
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        level = .floating
        // On the screen the user is on, also over an app in full screen.
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        contentMinSize = NSSize(width: 300, height: 180)
        let hosting = NSHostingController(rootView: QuickView(model: model, calculator: model.calculator).modifier(Themed()))
        hosting.sizingOptions = []
        contentViewController = hosting
        setContentSize(NSSize(width: 440, height: 300))
        center()
        setFrameAutosaveName("Calculator")
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) { close() }

    override func close() {
        model.calculator.flush()
        super.close()
    }

    /// The menus belong to the main window: ⌘W would close a terminal there.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.modifierFlags.contains(.command) else { return super.performKeyEquivalent(with: event) }
        if contentView?.performKeyEquivalent(with: event) == true { return true }
        let isShifted = event.modifierFlags.contains(.shift)
        let action: Selector? = switch event.charactersIgnoringModifiers?.lowercased() {
        case "x": #selector(NSText.cut(_:))
        case "c": #selector(NSText.copy(_:))
        case "v": #selector(NSTextView.pasteAsPlainText(_:))
        case "a": #selector(NSText.selectAll(_:))
        case "z": isShifted ? Selector(("redo:")) : Selector(("undo:"))
        case "w": #selector(NSWindow.performClose(_:))
        case "s": #selector(saveAsSheet)
        case "q", ",", "h": nil
        // Nothing, rather than something in a window that isn't in front.
        default: #selector(ignore)
        }
        guard let action else { return super.performKeyEquivalent(with: event) }
        NSApp.sendAction(action, to: nil, from: self)
        return true
    }

    @objc private func ignore() {}

    @objc func saveAsSheet() {
        // The question for its name is in the main window.
        guard !model.calculator.quick.text.allSatisfy(\.isWhitespace) else { return }
        close()
        model.openWindow()
        model.page = .calculator
        model.calculator.select(nil)
        KeepButton.ask(model, model.calculator)
    }
}

private struct QuickView: View {
    let model: AppModel
    let calculator: CalculatorModel
    @ViewState private var problem: String?

    var body: some View {
        let draft = calculator.quick
        VStack(spacing: 0) {
            SheetEditor(draft, problem: $problem, focusesOnAppear: true)
                .overlay(alignment: .topLeading) { if draft.text.isEmpty { SheetExample().padding(.leading, 19).padding(.top, 14) } }
            HStack(spacing: 0) {
                SheetFooter(problem: problem)
                HStack(spacing: 10) {
                    Button("Clear") { draft.text = "" }.help("Start over")
                    Button("Save as Sheet…") { (NSApp.keyWindow as? CalculatorPanel)?.saveAsSheet() }.help("Keep it as a file (⌘S)")
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .fixedSize()
                .disabled(draft.text.allSatisfy(\.isWhitespace))
                .padding(.trailing, 14)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
    }
}

/// Settings for the shortcut.
struct CalculatorSettings: View {
    let quick: QuickCalculator

    var body: some View {
        Form {
            Section {
                LabeledContent("Shortcut") { HotKeyField(quick: quick) }
                if let problem = quick.problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            } header: { Text("Calculator window") } footer: {
                Text("Opens a small calculator over any app, and closes it again. While a shortcut is set, Kitbag stays in the menu bar when you close its window.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct HotKeyField: View {
    let quick: QuickCalculator
    @ViewState private var isRecording = false
    @ViewState private var isRefused = false
    @ViewState private var monitor: Any?

    var body: some View {
        HStack {
            if isRefused { Text("Use two of ⌃ ⌥ ⇧ ⌘ with a key").font(.caption).foregroundStyle(.secondary) }
            Button(isRecording ? "Press keys…" : quick.hotKey?.text ?? "Set Shortcut…") { isRecording ? stop() : record() }
                .accessibilityLabel(isRecording ? "Press the new keys" : "Shortcut: \(quick.hotKey?.text ?? "none")")
            if quick.hotKey != nil, !isRecording { Button("Remove") { quick.hotKey = nil } }
        }
        .onDisappear { if isRecording { stop() } }
    }

    private func record() {
        (isRecording, isRefused) = (true, false)
        quick.pause()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stop() } else if let key = HotKey(event) { stop(); quick.hotKey = key } else { isRefused = true }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        (monitor, isRecording, isRefused) = (nil, false, false)
        quick.start()
    }
}
