import AppKit
import Calculator
import SwiftUI

/// Text with the answer of each line at the right.
struct SheetEditor: NSViewRepresentable {
    let draft: SheetDraft
    let text: String
    let sheet: Calculation
    /// Why the line with the cursor has no answer.
    @Binding var problem: String?
    var focusesOnAppear = false
    @AppStorage(SettingKey.calculatorPlaces) private var places = 6
    @AppStorage(SettingKey.calculatorGroups) private var groups = true
    @AppStorage(SettingKey.calculatorLarge) private var large = Format.Large.digits

    init(_ draft: SheetDraft, problem: Binding<String?>, focusesOnAppear: Bool = false) {
        (self.draft, text, sheet, _problem, self.focusesOnAppear) = (draft, draft.text, draft.sheet, problem, focusesOnAppear)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let view = SheetTextView(usingTextLayoutManager: false)
        view.delegate = context.coordinator
        view.string = text
        view.format = Format(places: places, groups: groups, large: large)
        let scroll = SheetScrollView()
        scroll.documentView = view
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(view, selector: #selector(SheetTextView.scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        view.show(sheet)
        if focusesOnAppear {
            DispatchQueue.main.async {
                view.window?.makeFirstResponder(view)
                view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
            }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        let view = scroll.documentView as! SheetTextView
        if view.string != text, !view.hasMarkedText() {
            // Like typing, so ⌘Z brings back what was cleared.
            let all = NSRange(location: 0, length: view.string.utf16.count)
            if view.shouldChangeText(in: all, replacementString: text) {
                view.textStorage?.replaceCharacters(in: all, with: text)
                view.didChangeText()
            }
        }
        view.format = Format(places: places, groups: groups, large: large)
        view.show(sheet)
        context.coordinator.tellProblem(view)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SheetEditor
        init(_ parent: SheetEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? SheetTextView, !view.hasMarkedText() else { return }
            parent.draft.text = view.string
            view.show(parent.draft.sheet)
            tellProblem(view)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? SheetTextView else { return }
            view.needsLayout = true
            tellProblem(view)
        }

        func tellProblem(_ view: SheetTextView) {
            // Not while SwiftUI is updating.
            DispatchQueue.main.async { [self] in
                let new = view.currentLine?.problem
                if parent.problem != new { parent.problem = new }
            }
        }
    }
}

/// A text view doesn't tell VoiceOver about views inside it, so this does.
private final class SheetScrollView: NSScrollView {
    override func accessibilityChildren() -> [Any]? {
        (super.accessibilityChildren() ?? []) + ((documentView as? SheetTextView)?.buttons.filter { !$0.isHidden }.compactMap(\.cell) ?? [])
    }
}

final class SheetTextView: NSTextView {
    /// Tests use another one, to leave the user's clipboard alone.
    static var pasteboard = NSPasteboard.general
    private var sheet = Calculation("")
    /// How the answers are written.
    var format = Format.standard { didSet { if format != oldValue { needsLayout = true } } }
    fileprivate private(set) var buttons: [AnswerButton] = []
    private static let regular = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
    private static let bold = NSFont.monospacedSystemFont(ofSize: 14, weight: .bold)
    private static let margin = NSSize(width: 14, height: 14)

    convenience init(usingTextLayoutManager: Bool) {
        let storage = NSTextStorage(), manager = NSLayoutManager(), container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        self.init(frame: .zero, textContainer: container)
        font = Self.regular
        typingAttributes = [.font: Self.regular, .foregroundColor: NSColor.textColor]
        isRichText = false
        allowsUndo = true
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        drawsBackground = false
        textContainerInset = Self.margin
        container.widthTracksTextView = false
        isVerticallyResizable = true
        isHorizontallyResizable = false
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        autoresizingMask = .width
        setAccessibilityLabel("Calculation")
    }

    /// The text ends where the answers begin.
    private var answerWidth: CGFloat { min(max(bounds.width * 0.4, 90), 380) }

    override func setFrameSize(_ size: NSSize) {
        // At least the whole visible area, so a click below the text reaches it.
        super.setFrameSize(NSSize(width: size.width, height: max(size.height, enclosingScrollView?.contentSize.height ?? 0)))
        let width = max(bounds.width - answerWidth - Self.margin.width, 60)
        if textContainer?.size.width != width { textContainer?.size = NSSize(width: width, height: .greatestFiniteMagnitude) }
        needsLayout = true
    }

    /// Not any earlier: a long text changes this view's size while its lines are still being placed.
    override func layout() {
        super.layout()
        placeAnswers()
    }

    // MARK: Answers

    func show(_ new: Calculation) {
        sheet = new
        guard let storage = textStorage else { return }
        storage.beginEditing()
        let all = NSRange(location: 0, length: storage.length)
        storage.addAttributes([.foregroundColor: NSColor.textColor, .font: Self.regular], range: all)
        for (range, mark) in sheet.marks where range.upperBound <= storage.length {
            switch mark {
            case .heading: storage.addAttribute(.font, value: Self.bold, range: range)
            case .comment: storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: range)
            case .label: storage.addAttribute(.foregroundColor, value: NSColor.systemTeal, range: range)
            case .name: storage.addAttribute(.foregroundColor, value: NSColor.systemPurple, range: range)
            case .ignored: storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: range)
            }
        }
        storage.endEditing()
        typingAttributes = [.font: Self.regular, .foregroundColor: NSColor.textColor]
        needsLayout = true
    }

    /// The last line that starts at or before this place.
    private func line(at location: Int) -> Int {
        var low = 0, high = sheet.lines.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if sheet.lines[middle].start <= location { low = middle } else { high = middle - 1 }
        }
        return low
    }

    private var currentIndex: Int { line(at: selectedRange().location) }
    var currentLine: Calculation.Line? { sheet.lines.isEmpty ? nil : sheet.lines[currentIndex] }

    @objc func scrolled() { needsLayout = true }

    /// Only for the lines on screen.
    private func placeAnswers() {
        guard let manager = layoutManager, let container = textContainer, !sheet.lines.isEmpty else { return }
        let length = string.utf16.count, origin = textContainerOrigin
        let glyphs = manager.glyphRange(forBoundingRect: visibleRect.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
        let shown = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var used = 0
        let current = currentIndex
        for index in line(at: shown.location)...line(at: shown.upperBound) {
            let line = sheet.lines[index]
            guard line.start <= length, line.value != nil || (line.problem != nil && index != current) else { continue }
            let frame = line.start < length ? manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: line.start), effectiveRange: nil) : manager.extraLineFragmentRect
            if used == buttons.count {
                buttons.append(AnswerButton())
                addSubview(buttons[used])
            }
            let button = buttons[used]
            used += 1
            button.isHidden = false
            button.show(line, format)
            button.onProblem = { [weak self] in
                self?.window?.makeFirstResponder(self)
                self?.setSelectedRange(NSRange(location: line.start, length: 0))
            }
            button.onWrite = { [weak self] in self?.write($0, at: line.start) }
            button.frame = NSRect(x: bounds.width - answerWidth, y: frame.minY + origin.y, width: answerWidth - Self.margin.width, height: frame.height)
        }
        for button in buttons[used...] { button.isHidden = true }
    }

    /// Puts `to 2 dp` or the like at the end of a line, as if it were typed. `nil` takes it away.
    private func write(_ phrase: String?, at start: Int) {
        let text = string as NSString
        guard start <= text.length else { return }
        var range = text.lineRange(for: NSRange(location: start, length: 0))
        while range.length > 0, let last = Unicode.Scalar(text.character(at: range.upperBound - 1)), CharacterSet.newlines.contains(last) { range.length -= 1 }
        let new = Calculation.line(text.substring(with: range), written: phrase)
        guard new != text.substring(with: range), shouldChangeText(in: range, replacementString: new) else { return }
        textStorage?.replaceCharacters(in: range, with: new)
        didChangeText()
    }

    // MARK: Keys

    /// ⇧⌘C copies the answer of the line with the cursor.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "c" {
            let index = currentIndex
            guard let value = currentLine?.value else { NSSound.beep(); return true }
            AnswerButton.copy(value, format)
            buttons.first { !$0.isHidden && $0.line?.start == sheet.lines[index].start }?.flash()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// An answer that a click copies, or a sign that the line has none.
private final class AnswerButton: NSButton {
    private(set) var line: Calculation.Line?
    private var format = Format.standard
    var onProblem: () -> Void = {}
    /// Writes how to show the answer into its line.
    var onWrite: (String?) -> Void = { _ in }
    private var flashing: Task<Void, Never>?

    init() {
        super.init(frame: .zero)
        isBordered = false
        alignment = .right
        lineBreakMode = .byTruncatingTail
        font = .monospacedSystemFont(ofSize: 14, weight: .semibold)
        target = self
        action = #selector(press)
        refusesFirstResponder = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func show(_ new: Calculation.Line, _ format: Format) {
        guard line != new || self.format != format || title.isEmpty else { return }
        flashing?.cancel()
        (line, self.format) = (new, format)
        if let value = new.value {
            title = value.text(format)
            contentTintColor = .labelColor
            toolTip = "Copy \(value.copyText(format))"
            cell?.setAccessibilityLabel("Answer: \(title)")
        } else {
            title = "?"
            contentTintColor = .tertiaryLabelColor
            toolTip = new.problem
            cell?.setAccessibilityLabel("No answer: \(new.problem ?? "")")
        }
    }

    static func copy(_ value: Value, _ format: Format) {
        SheetTextView.pasteboard.clearContents()
        SheetTextView.pasteboard.setString(value.copyText(format), forType: .string)
    }

    /// A right click chooses how this one answer is written.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard line?.value != nil else { return nil }
        let menu = NSMenu()
        func add(_ title: String, _ phrase: String?) {
            let item = NSMenuItem(title: title, action: #selector(write), keyEquivalent: "")
            (item.target, item.representedObject) = (self, phrase)
            menu.addItem(item)
        }
        menu.addItem(withTitle: "Copy", action: #selector(press), keyEquivalent: "").target = self
        menu.addItem(.separator())
        for places in [0, 1, 2, 3, 4, 6, 8] { add(places == 1 ? "1 Decimal" : "\(places) Decimals", "to \(places) dp") }
        menu.addItem(.separator())
        add("Scientific", "as sci")
        add("As in Settings", nil)
        return menu
    }

    @objc private func write(_ item: NSMenuItem) { onWrite(item.representedObject as? String) }

    func flash() {
        flashing?.cancel()
        title = "Copied"
        contentTintColor = .secondaryLabelColor
        flashing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled, let self, let line else { return }
            title = ""
            show(line, format)
        }
    }

    @objc private func press() {
        guard let value = line?.value else { return onProblem() }
        Self.copy(value, format)
        flash()
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}
