import Snippets
import SwiftUI

/// The button on the Terminal page that puts a snippet at the prompt of the open connection.
struct SnippetPickerButton: View {
    let model: AppModel
    let group: TerminalGroup
    let session: TerminalSession

    var body: some View {
        Button("Snippets", systemImage: SidebarPage.snippets.symbol) { group.isPickingSnippet = true }
            .glassButton()
            .accessibilityLabel("Insert Snippet")
            .disabled(session.phase != .running)
            .help("Send a snippet to this connection (⇧⌘K)")
            .popover(isPresented: Bindable(group).isPickingSnippet, arrowEdge: .bottom) { SnippetPicker(model: model, group: group, session: session) }
    }
}

private struct SnippetPicker: View {
    let model: AppModel
    let group: TerminalGroup
    let session: TerminalSession
    @ViewState private var query = ""
    @ViewState private var highlighted: String?

    /// One row for each piece of code.
    private struct Choice: Identifiable {
        let id: String, title: String, code: String, language: String
    }

    private var choices: [Choice] {
        Snippet.matching(query, in: model.snippets.snippets, pinnedFirst: query.isEmpty)
            .flatMap { snippet in
                snippet.parts.enumerated().filter { !TerminalInput.visible($1.code).isEmpty }.map { index, part in
                    Choice(id: "\(snippet.path)#\(index)", title: part.title.isEmpty ? snippet.title : "\(snippet.title): \(part.title)", code: part.code, language: part.language)
                }
            }
    }

    var body: some View {
        let snippets = model.snippets, choices = choices
        VStack(spacing: 0) {
            switch snippets.phase {
            case .noFolder, .failed:
                VStack(spacing: 10) {
                    Text(snippets.phase == .noFolder ? "Choose a folder for your snippets first." : "Your snippets can’t be read.").foregroundStyle(.secondary)
                    Button("Open Snippets") { close(); model.openWindow(); model.page = .snippets }.glassButton()
                }
                .frame(maxWidth: .infinity, minHeight: 110)
            case .loading: ProgressView().frame(maxWidth: .infinity, minHeight: 110)
            case .ready:
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    PlainTextField(placeholder: "Search snippets", text: $query, focusesOnAppear: true,
                                   onSubmit: { use(current(choices), runs: false) }, onMove: { move(by: $0, in: choices) }, onCancel: close)
                }
                .padding(12)
                Divider()
                if choices.isEmpty {
                    Text(query.isEmpty ? "No snippets yet." : "No matches for “\(query)”.").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 90)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 1) {
                                ForEach(choices) { choice in row(choice, isHighlighted: choice.id == current(choices)?.id).id(choice.id) }
                            }
                            .padding(6)
                        }
                        .frame(height: min(CGFloat(choices.count) * 45 + 12, 320))
                        .onChange(of: highlighted) { if let highlighted { proxy.scrollTo(highlighted) } }
                    }
                }
                Divider()
                HStack(spacing: 14) {
                    Label("Put at the prompt", systemImage: "return")
                    Text("⌘↩  Run right away")
                    Spacer()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        }
        .frame(width: 400)
        .background {
            // Looks again: the shortcut can keep the action of an older list.
            Button("Run snippet") { use(current(self.choices), runs: true) }.keyboardShortcut(.return, modifiers: .command).opacity(0).accessibilityHidden(true)
        }
        .onAppear { snippets.loadIfNeeded() }
        .onChange(of: query) { highlighted = nil }
    }

    private func row(_ choice: Choice, isHighlighted: Bool) -> some View {
        HStack(spacing: 8) {
            Button { use(choice, runs: false) } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(choice.title)
                    Text(TerminalInput.visible(choice.code).split(separator: "\n").first.map(String.init) ?? "").font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(choice.title)
            .help("Put it at the prompt")
            Button("Run \(choice.title)", systemImage: "play.fill") { use(choice, runs: true) }
                .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(isHighlighted ? .primary : .tertiary)
                .help("Run it right away (⌘↩)")
        }
        .padding(.horizontal, 10)
        .frame(height: 44)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(isHighlighted ? AnyShapeStyle(.tint.opacity(0.15)) : AnyShapeStyle(.clear)))
        .onHover { if $0 { highlighted = choice.id } }
    }

    private func current(_ choices: [Choice]) -> Choice? { choices.first { $0.id == highlighted } ?? choices.first }

    private func move(by step: Int, in choices: [Choice]) {
        guard let index = choices.firstIndex(where: { $0.id == current(choices)?.id }) else { return }
        highlighted = choices[(index + step).clamped(to: 0...(choices.count - 1))].id
    }

    private func use(_ choice: Choice?, runs: Bool) {
        guard let choice, session.phase == .running else { return }
        close()
        model.insert(.init(title: choice.title, code: choice.code, language: choice.language, runs: runs, session: session.id), in: session)
    }

    private func close() { group.isPickingSnippet = false }
}

extension AppModel {
    /// Puts a snippet at the prompt, or asks first if something has to be filled in.
    func insert(_ sending: SnippetsModel.Sending, in session: TerminalSession) {
        // Several lines run on their own where pastes aren't held back. The sheet says so.
        if !FillIn.all(in: sending.code, sending.language).isEmpty || (TerminalInput.visible(sending.code).contains("\n") && !session.screen.waitsWithPastes) {
            snippets.sending = sending
            // The sheet is in the main window.
            if terminals.group(of: session)?.isQuick == true { openWindow() }
        } else {
            session.screen.insert(sending.code, runs: sending.runs)
            session.screen.focus()
        }
    }
}
