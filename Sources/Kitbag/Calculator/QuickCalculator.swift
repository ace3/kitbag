import AppKit
import Calculator
import SwiftUI

/// The small window over every app, and the shortcut that opens it.
@Observable
final class QuickCalculator {
    @ObservationIgnored weak var model: AppModel?
    let shortcut: GlobalShortcut
    @ObservationIgnored private var panel: CalculatorPanel?

    init(defaults: UserDefaults) {
        shortcut = GlobalShortcut(id: 1, key: SettingKey.calculatorShortcut, defaults: defaults)
        shortcut.action = { [weak self] in self?.toggle() }
    }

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
    @ViewState private var chosen: Range<Int>?

    var body: some View {
        let draft = calculator.quick
        VStack(spacing: 0) {
            SheetEditor(draft, problem: $problem, chosen: $chosen, focusesOnAppear: true)
                .overlay(alignment: .topLeading) { if draft.text.isEmpty { SheetExample().padding(.leading, 19).padding(.top, 14) } }
            HStack(spacing: 0) {
                SheetFooter(problem: problem, sheet: draft.sheet, chosen: chosen)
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

/// Settings for the answers and the shortcut.
struct CalculatorSettings: View {
    let quick: QuickCalculator
    let calculator: CalculatorModel
    @AppStorage(SettingKey.calculatorPlaces) private var places = 6
    @AppStorage(SettingKey.calculatorGroups) private var groups = true
    @AppStorage(SettingKey.calculatorLarge) private var large = Format.Large.digits
    @AppStorage(SettingKey.calculatorTextSize) private var size = 14.0

    var body: some View {
        let format = Format(places: places, groups: groups, large: large)
        Form {
            Section {
                Stepper("Text size: \(Int(size))", value: $size, in: 10...32, step: 1)
                Picker("Decimals", selection: $places) {
                    ForEach([0, 1, 2, 3, 4, 6, 8, 10, 12, 15], id: \.self) { Text("Up to \($0)").tag($0) }
                    Text("All").tag(Format.mostPlaces)
                }
                Toggle("Commas between thousands", isOn: $groups)
                Picker("Large numbers", selection: $large) {
                    Text("All digits").tag(Format.Large.digits)
                    Text("Short, as 1.7M").tag(Format.Large.symbols)
                    Text("Scientific from 21 digits, as 1.7e21").tag(Format.Large.scientific)
                }
                LabeledContent("Example") { Text(Calculation("1234567.891 / 7").lines[0].value?.text(format) ?? "").monospaced().foregroundStyle(.secondary) }
            } header: { Text("Answers") } footer: {
                Text("Only how answers look. Later lines use every digit. To show one answer another way, right-click it, or end its line with “to 2 dp”.").font(.caption).foregroundStyle(.secondary)
            }
            Section {
                let names = Calculation(calculator.definitions).names
                TextEditor(text: Binding { calculator.definitions } set: { calculator.definitions = $0 })
                    .font(.system(size: 13, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .frame(height: 96)
                    .accessibilityLabel("Names for every sheet")
                if !names.isEmpty {
                    LabeledContent(names.count == 1 ? "1 name" : "\(names.count) names") {
                        Text(names.keys.sorted().map { "\($0) = \(names[$0]!.text(format))" }.joined(separator: "\n")).monospaced().foregroundStyle(.secondary).multilineTextAlignment(.trailing).lineLimit(6)
                    }
                }
            } header: { Text("Names for every sheet") } footer: {
                Text("One on each line, as in “unit = 10^3”. What a currency is worth goes here too, as in “1 BTC = 60000 USD”. A sheet can give a name another value for itself.").font(.caption).foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Shortcut") { HotKeyField(shortcut: quick.shortcut) }
                if let problem = quick.shortcut.problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            } header: { Text("Calculator window") } footer: {
                Text("Opens a small calculator over any app, and closes it again. While a shortcut is set, Kitbag stays in the menu bar when you close its window.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}
