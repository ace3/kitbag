import AppKit
import Snippets
import SwiftUI

/// One value that can be edited in place. Return and leaving the field keep it, Escape takes it back.
struct EditField: View {
    let value: String
    var placeholder = ""
    /// What VoiceOver calls it.
    let label: String
    var alignment: NSTextAlignment = .right
    var focusesOnAppear = false
    /// Returns whether the value was accepted.
    let onCommit: (String) -> Bool
    var onEnd: () -> Void = {}

    @ViewState private var text = ""
    /// The last value handed over, so leaving the field after Return doesn't do it twice.
    @ViewState private var handled = ""

    var body: some View {
        PlainTextField(placeholder: placeholder, text: $text, font: .preferredFont(forTextStyle: .callout), focusesOnAppear: focusesOnAppear, alignment: alignment,
                       onSubmit: submit, onCancel: cancel, onEndEditing: { commit(); onEnd() })
            .onChange(of: value, initial: true) { text = value; handled = value }
            // A panel that closes doesn't always end the editing first.
            .onDisappear(perform: commit)
            .accessibilityLabel(label)
    }

    private func commit() {
        guard text != handled else { return }
        handled = text
        if !onCommit(text) { text = value; handled = value }
    }

    /// Also gives up the keyboard, so ⌘Z then undoes the change and not the typing.
    private func submit() {
        commit()
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    private func cancel() {
        text = value
        handled = value
        NSApp.keyWindow?.makeFirstResponder(nil)
        onEnd()
    }
}

/// Plain text in a fixed-width font, without the automatic quotes and dashes that would break a config.
struct CodeEditor: NSViewRepresentable {
    @Binding var text: String
    var isEditable = true
    /// What VoiceOver calls it.
    var label = "Host text"
    /// Colors the code. `nil` leaves it plain.
    var language: String?

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollablePlainDocumentContentTextView()
        let view = scroll.documentView as! NSTextView
        view.delegate = context.coordinator
        view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        view.isRichText = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: 6, height: 10)
        view.setAccessibilityLabel(label)
        scroll.drawsBackground = false
        // Long lines scroll sideways, as in any code editor.
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        view.isHorizontallyResizable = true
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        let view = scroll.documentView as! NSTextView
        view.isEditable = isEditable
        let isNew = view.string != text && !view.hasMarkedText()
        if isNew { view.string = text }
        guard let language else { view.textColor = .textColor; return }
        if isNew || context.coordinator.colored != language { context.coordinator.color(view) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CodeEditor
        init(_ parent: CodeEditor) { self.parent = parent }

        /// The language the text was colored for.
        private(set) var colored: String?

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView, !view.hasMarkedText() else { return }
            parent.text = view.string
            if parent.language != nil { color(view) }
        }

        func color(_ view: NSTextView) {
            guard let language = parent.language, let storage = view.textStorage else { return }
            colored = language
            storage.beginEditing()
            storage.addAttribute(.foregroundColor, value: NSColor.textColor, range: NSRange(location: 0, length: storage.length))
            for token in Colors.tokens(view.string, language) where token.range.upperBound <= storage.length { storage.addAttribute(.foregroundColor, value: Self.color(of: token.kind), range: token.range) }
            storage.endEditing()
            view.typingAttributes[.foregroundColor] = NSColor.textColor
        }

        private static func color(of kind: Colors.Kind) -> NSColor {
            switch kind {
            case .comment: .secondaryLabelColor
            case .string: .systemRed
            case .number: .systemBlue
            case .keyword: .systemPink
            case .key: .systemTeal
            case .variable: .systemIndigo
            case .removed: .systemRed
            case .fillIn: .systemOrange
            }
        }
    }
}
