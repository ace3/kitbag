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
    /// The lines of the selection, if it has more than one.
    @Binding var chosen: Range<Int>?
    var focusesOnAppear = false
    @AppStorage(SettingKey.calculatorPlaces) private var places = 6
    @AppStorage(SettingKey.calculatorGroups) private var groups = true
    @AppStorage(SettingKey.calculatorLarge) private var large = Format.Large.digits

    init(_ draft: SheetDraft, problem: Binding<String?>, chosen: Binding<Range<Int>?> = .constant(nil), focusesOnAppear: Bool = false) {
        (self.draft, text, sheet, _problem, _chosen, self.focusesOnAppear) = (draft, draft.text, draft.sheet, problem, chosen, focusesOnAppear)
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
                let new = view.currentLine?.problem, lines = view.chosenLines
                if parent.problem != new { parent.problem = new }
                if parent.chosen != lines { parent.chosen = lines }
            }
        }

        /// The cursor never stands inside `line3`.
        func textView(_ textView: NSTextView, willChangeSelectionFromCharacterRange old: NSRange, toCharacterRange new: NSRange) -> NSRange {
            (textView as? SheetTextView)?.aroundPills(new, from: old) ?? new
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
    var format = Format.standard { didSet { if format != oldValue { show(sheet) } } }
    private var pills: PillLayout { layoutManager as! PillLayout }
    /// How the numbers of the lines change with the edit that is going on.
    private var renumbering: Renumbering?
    private var isRenumbering = false
    fileprivate private(set) var buttons: [AnswerButton] = []
    private static let regular = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
    private static let bold = NSFont.monospacedSystemFont(ofSize: 14, weight: .bold)
    private static let margin = NSSize(width: 14, height: 14)

    convenience init(usingTextLayoutManager: Bool) {
        let storage = NSTextStorage(), manager = PillLayout(), container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        manager.delegate = manager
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
        let text = storage.string as NSString
        pills.show(new.references.filter { $0.range.upperBound <= storage.length }.map { PillLayout.Pill(range: $0.range, text: $0.value?.text(format) ?? "?", isBroken: $0.value == nil) })
        storage.beginEditing()
        let all = NSRange(location: 0, length: storage.length)
        storage.removeAttribute(.toolTip, range: all)
        storage.addAttributes([.foregroundColor: NSColor.textColor, .font: Self.regular], range: all)
        for use in new.uses where use.range.upperBound <= storage.length { storage.addAttribute(.toolTip, value: use.value.text(format), range: use.range) }
        for reference in new.references where reference.range.upperBound <= storage.length {
            guard let line = reference.line, new.lines[line].start <= text.length else { continue }
            let range = text.lineRange(for: NSRange(location: new.lines[line].start, length: 0))
            storage.addAttribute(.toolTip, value: "Line \(line + 1): \(text.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))", range: reference.range)
        }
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

    /// The lines of the selection, if it has more than one.
    var chosenLines: Range<Int>? {
        let range = selectedRange()
        guard range.length > 0, !sheet.lines.isEmpty else { return nil }
        let first = line(at: range.location), last = line(at: range.upperBound - 1)
        return first < last ? first..<(last + 1) : nil
    }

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
            button.onUse = { [weak self] in self?.refer(to: index) }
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

    // MARK: References

    /// Puts `line3` at the cursor, if that line is above it and has an answer.
    func refer(to index: Int) {
        let range = selectedRange(), text = string as NSString
        guard sheet.lines.indices.contains(index), sheet.lines[index].value != nil, index < line(at: range.location) else { return NSSound.beep() }
        window?.makeFirstResponder(self)
        // "2 * line3", not "2 *line3".
        let before = range.location > 0 ? Unicode.Scalar(text.character(at: range.location - 1)) : nil
        let isApart = before.map { CharacterSet.whitespacesAndNewlines.contains($0) || $0 == "(" } ?? true
        insertText((isApart ? "" : " ") + "line\(index + 1)", replacementRange: range)
    }

    /// ⌘\ uses the nearest answer above the cursor.
    private func referToLineAbove() {
        guard !sheet.lines.isEmpty, let index = sheet.lines[..<currentIndex].lastIndex(where: { $0.value != nil }) else { return NSSound.beep() }
        refer(to: index)
    }

    /// Moves a cursor that would stand inside `line3` to its edge, and makes a selection take all of it.
    fileprivate func aroundPills(_ new: NSRange, from old: NSRange) -> NSRange {
        guard !hasMarkedText() else { return new }
        if new.length == 0 {
            guard let pill = pills.pill(at: new.location), new.location > pill.range.location else { return new }
            return NSRange(location: new.location > old.location ? pill.range.upperBound : pill.range.location, length: 0)
        }
        var (start, end) = (new.location, new.upperBound)
        if let pill = pills.pill(at: start) { start = pill.range.location }
        if let pill = pills.pill(at: end - 1) { end = pill.range.upperBound }
        return NSRange(location: start, length: end - start)
    }

    private func replace(_ range: NSRange, with new: String) {
        guard shouldChangeText(in: range, replacementString: new) else { return }
        textStorage?.replaceCharacters(in: range, with: new)
        didChangeText()
    }

    /// `line3` goes as a whole.
    override func deleteBackward(_ sender: Any?) {
        let range = selectedRange()
        guard range.length == 0, range.location > 0, let pill = pills.pill(at: range.location - 1) else { return super.deleteBackward(sender) }
        replace(pill.range, with: "")
    }

    override func deleteForward(_ sender: Any?) {
        let range = selectedRange()
        guard range.length == 0, let pill = pills.pill(at: range.location) else { return super.deleteForward(sender) }
        replace(pill.range, with: "")
    }

    /// What is typed next to `line3` doesn't become a part of it.
    override func insertText(_ string: Any, replacementRange: NSRange) {
        guard var new = string as? String, !hasMarkedText(), !new.isEmpty else { return super.insertText(string, replacementRange: replacementRange) }
        let range = replacementRange.location == NSNotFound ? selectedRange() : replacementRange
        func joins(_ character: Character?) -> Bool { character.map { $0.isLetter || $0.isNumber || $0 == "_" } ?? false }
        if range.location > 0, pills.pill(at: range.location - 1) != nil, pills.pill(at: range.location - 1)?.range.upperBound == range.location, joins(new.first) { new = " " + new }
        if let pill = pills.pill(at: range.upperBound), pill.range.location == range.upperBound, joins(new.last) { new += " " }
        super.insertText(new, replacementRange: replacementRange)
    }

    override func shouldChangeText(inRanges ranges: [NSValue], replacementStrings: [String]?) -> Bool {
        renumbering = nil
        if !isRenumbering, undoManager?.isUndoing != true, undoManager?.isRedoing != true, ranges.count == 1, let new = replacementStrings?.first, string.localizedCaseInsensitiveContains("line") {
            renumbering = Renumbering(string, replacing: ranges[0].rangeValue, with: new)
            // One ⌘Z takes back the edit and the new numbers together.
            if renumbering != nil { breakUndoCoalescing() }
        }
        guard super.shouldChangeText(inRanges: ranges, replacementStrings: replacementStrings) else { renumbering = nil; return false }
        return true
    }

    /// After lines were added or removed, every `line3` below still points to its line.
    override func didChangeText() {
        if let change = renumbering {
            renumbering = nil
            isRenumbering = true
            var selection = selectedRange()
            for edit in change.edits(in: string) where shouldChangeText(in: edit.range, replacementString: edit.text) {
                textStorage?.replaceCharacters(in: edit.range, with: edit.text)
                if edit.range.upperBound <= selection.location { selection.location += (edit.text as NSString).length - edit.range.length }
            }
            setSelectedRange(selection)
            isRenumbering = false
            breakUndoCoalescing()
        }
        super.didChangeText()
    }

    // MARK: Names

    /// Escape finishes a name that was started.
    override func cancelOperation(_ sender: Any?) {
        var index = 0
        if selectedRange().length == 0, completions(forPartialWordRange: rangeForUserCompletion, indexOfSelectedItem: &index)?.isEmpty == false { return complete(sender) }
        nextResponder?.tryToPerform(#selector(cancelOperation(_:)), with: sender)
    }

    override func completions(forPartialWordRange range: NSRange, indexOfSelectedItem index: UnsafeMutablePointer<Int>) -> [String]? {
        guard range.location != NSNotFound, range.length > 0, range.upperBound <= string.utf16.count else { return [] }
        let start = (string as NSString).substring(with: range).lowercased()
        index.pointee = 0
        return sheet.names.keys.filter { $0.hasPrefix(start) && $0 != start }.sorted()
    }

    // MARK: Keys

    /// ⇧⌘C copies the answer of the line with the cursor, ⌘\ uses the answer above, and ⌘T adds a total.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function]), key = event.charactersIgnoringModifiers?.lowercased()
        if flags == [.command, .shift], key == "c" {
            let index = currentIndex
            guard let value = currentLine?.value else { NSSound.beep(); return true }
            AnswerButton.copy(value, format)
            buttons.first { !$0.isHidden && $0.line?.start == sheet.lines[index].start }?.flash()
            return true
        }
        if flags == .command, key == "\\" { referToLineAbove(); return true }
        if flags == .command, key == "t" { addTotal(); return true }
        return super.performKeyEquivalent(with: event)
    }

    /// The shortcuts of a sheet, where they can be found.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        let use = NSMenuItem(title: "Use the Answer Above", action: #selector(useAnswerAbove), keyEquivalent: "\\"), total = NSMenuItem(title: "Add a Total", action: #selector(addTotalLine), keyEquivalent: "t")
        for (index, item) in [use, total, .separator()].enumerated() {
            item.target = self
            menu.insertItem(item, at: index)
        }
        return menu
    }

    @objc private func useAnswerAbove() { referToLineAbove() }
    @objc private func addTotalLine() { addTotal() }

    /// A line that adds up the ones above it, below the line with the cursor.
    private func addTotal() {
        let text = string as NSString
        var range = text.lineRange(for: NSRange(location: min(selectedRange().upperBound, text.length), length: 0))
        while range.length > 0, let last = Unicode.Scalar(text.character(at: range.upperBound - 1)), CharacterSet.newlines.contains(last) { range.length -= 1 }
        let isEmpty = text.substring(with: range).allSatisfy(\.isWhitespace)
        insertText(isEmpty ? "total" : "\ntotal", replacementRange: isEmpty ? range : NSRange(location: range.upperBound, length: 0))
    }
}

/// Lays out the text with each `line3` as a pill that shows the answer it stands for.
nonisolated final class PillLayout: NSLayoutManager, NSLayoutManagerDelegate {
    struct Pill: Equatable {
        var range: NSRange
        var text: String
        var isBroken: Bool
        var width: CGFloat { ceil((text as NSString).size(withAttributes: [.font: PillLayout.font]).width) + 14 }
    }

    /// Never changed.
    nonisolated(unsafe) static let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .medium)
    /// In the order of the text.
    private(set) var pills: [Pill] = []

    func show(_ new: [Pill]) {
        let new = new.sorted { $0.range.location < $1.range.location }
        guard new != pills else { return }
        let length = textStorage?.length ?? 0, old = pills
        pills = new
        for range in (old + new).map(\.range) where range.location < length {
            let range = NSRange(location: range.location, length: min(range.length, length - range.location))
            invalidateGlyphs(forCharacterRange: range, changeInLength: 0, actualCharacterRange: nil)
            invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
        }
    }

    /// The one this character is a part of.
    func pill(at character: Int) -> Pill? {
        var low = 0, high = pills.count - 1
        while low <= high {
            let middle = (low + high) / 2, range = pills[middle].range
            if range.contains(character) { return pills[middle] }
            if range.location > character { high = middle - 1 } else { low = middle + 1 }
        }
        return nil
    }

    /// The first character of a pill takes its room, and the others take none.
    func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>, properties: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes: UnsafePointer<Int>, font: NSFont, forGlyphRange range: NSRange) -> Int {
        guard !pills.isEmpty else { return 0 }
        var new = Array(UnsafeBufferPointer(start: properties, count: range.length)), isChanged = false
        for index in 0..<range.length {
            guard let pill = pill(at: characterIndexes[index]) else { continue }
            new[index] = characterIndexes[index] == pill.range.location ? .controlCharacter : .null
            isChanged = true
        }
        guard isChanged else { return 0 }
        setGlyphs(glyphs, properties: new, characterIndexes: characterIndexes, font: font, forGlyphRange: range)
        return range.length
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction, forControlCharacterAt character: Int) -> NSLayoutManager.ControlCharacterAction {
        pill(at: character)?.range.location == character ? .whitespace : action
    }

    func layoutManager(_ layoutManager: NSLayoutManager, boundingBoxForControlGlyphAt glyph: Int, for container: NSTextContainer, proposedLineFragment proposed: NSRect, glyphPosition: NSPoint, characterIndex: Int) -> NSRect {
        guard let pill = pill(at: characterIndex) else { return .zero }
        return NSRect(x: glyphPosition.x, y: glyphPosition.y, width: pill.width, height: proposed.height)
    }

    override func drawGlyphs(forGlyphRange glyphs: NSRange, at origin: NSPoint) {
        super.drawGlyphs(forGlyphRange: glyphs, at: origin)
        let shown = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        for pill in pills where shown.contains(pill.range.location) {
            let glyph = glyphIndexForCharacter(at: pill.range.location), line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil), place = location(forGlyphAt: glyph)
            let frame = NSRect(x: origin.x + line.minX + place.x + 1, y: origin.y + line.minY + 1, width: pill.width - 2, height: line.height - 2)
            let color = pill.isBroken ? NSColor.systemOrange : NSColor.controlAccentColor
            color.withAlphaComponent(0.2).setFill()
            NSBezierPath(roundedRect: frame, xRadius: 5, yRadius: 5).fill()
            let text = pill.text as NSString, attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: pill.isBroken ? NSColor.systemOrange : NSColor.labelColor]
            let size = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2), withAttributes: attributes)
        }
    }
}

/// An answer that a click copies, or a sign that the line has none.
private final class AnswerButton: NSButton {
    private(set) var line: Calculation.Line?
    private var format = Format.standard
    var onProblem: () -> Void = {}
    /// Writes how to show the answer into its line.
    var onWrite: (String?) -> Void = { _ in }
    /// Puts a reference to this line at the cursor.
    var onUse: () -> Void = {}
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
        menu.addItem(withTitle: "Copy", action: #selector(copyAnswer), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Use at the Cursor", action: #selector(use), keyEquivalent: "").target = self
        menu.addItem(.separator())
        for places in [0, 1, 2, 3, 4, 6, 8] { add(places == 1 ? "1 Decimal" : "\(places) Decimals", "to \(places) dp") }
        menu.addItem(.separator())
        add("Scientific", "as sci")
        add("As in Settings", nil)
        return menu
    }

    @objc private func write(_ item: NSMenuItem) { onWrite(item.representedObject as? String) }
    @objc private func use() { onUse() }

    @objc private func copyAnswer() {
        guard let value = line?.value else { return }
        Self.copy(value, format)
        flash()
    }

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

    /// A click copies the answer. A double click puts a reference to it at the cursor.
    @objc private func press() {
        guard line?.value != nil else { return onProblem() }
        if NSApp.currentEvent?.clickCount == 2 { return onUse() }
        copyAnswer()
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}
