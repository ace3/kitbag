import SSHRuntime
import SwiftUI

/// The connections open in the app, one per tab.
struct TerminalPage: View {
    let model: AppModel

    var body: some View {
        let terminals = model.terminals
        if let session = terminals.selected {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    ScrollView(.horizontal) {
                        HStack(spacing: 4) {
                            ForEach(terminals.sessions) { TerminalTab(session: $0, isSelected: $0.id == session.id, terminals: terminals) }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                    }
                    .scrollIndicators(.never)
                    NewLocalTabButton(model: model).padding(.trailing, 8)
                    SnippetPickerButton(model: model, session: session).controlSize(.small).padding(.trailing, 12)
                }
                Divider()
                TerminalArea(screen: session.screen)
                    .id(session.screenID)
                    .padding(8)
                    .background(Color(nsColor: .textBackgroundColor))
                if session.phase == .running, let waiting = session.waiting { WaitingBar(session: session, waiting: waiting) }
                if case .ended(let code) = session.phase { EndedBar(model: model, session: session, code: code) }
            }
            .task {
                while !Task.isCancelled {
                    terminals.updatePlaces()
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        } else {
            ContentUnavailableView {
                Label("No Open Terminals", systemImage: "apple.terminal")
            } description: {
                Text("Open one on this Mac, or choose “Open in Kitbag” in a host’s menu.")
            } actions: {
                Button("New Tab on This Mac") { model.openLocalTerminal() }.glassButton(prominent: true)
                if model.terminalApp != .builtIn {
                    Button("Always Connect Here") { model.terminalApp = .builtIn }.glassButton()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct NewLocalTabButton: View {
    let model: AppModel

    var body: some View {
        Button("New Tab on This Mac", systemImage: "plus") { model.openLocalTerminal() }
            .labelStyle(.iconOnly)
            .glassButton(circle: true)
            .controlSize(.small)
            .help("New tab on this Mac (⌥⌘T)")
    }
}

private struct TerminalTab: View {
    let session: TerminalSession
    let isSelected: Bool
    let terminals: TerminalsModel

    var body: some View {
        HStack(spacing: 6) {
            Button { terminals.selectedID = session.id } label: {
                HStack(spacing: 6) {
                    Circle().fill(session.phase == .running ? Color.green : Color.secondary).frame(width: 7, height: 7)
                    Text(session.alias).fontWeight(.medium)
                    let detail = session.title.isEmpty ? session.place : session.title
                    if !detail.isEmpty { Text(detail).foregroundStyle(.secondary).truncationMode(.middle).frame(maxWidth: 160) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(session.alias), \(session.phase == .running ? "open" : "ended")")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            Button("Close \(session.alias)", systemImage: "xmark") { terminals.close(session) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .controlSize(.small)
                .foregroundStyle(.secondary)
                .help("Close (⌘W)")
        }
        .font(.callout)
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(isSelected ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

/// The app can't tell a prompt from a question for a password, so the user says when.
private struct WaitingBar: View {
    let session: TerminalSession
    let waiting: TerminalSession.Waiting

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                Image(systemName: SidebarPage.snippets.symbol).foregroundStyle(.secondary)
                Text("“\(waiting.title)” goes in when you see the prompt.").lineLimit(1)
                Spacer()
                Button("Don’t Send") { session.waiting = nil }.glassButton()
                Button(waiting.runs ? "Send and Run" : "Send") {
                    session.waiting = nil
                    session.screen.insert(waiting.code, runs: waiting.runs)
                    session.screen.focus()
                }
                .glassButton(prominent: true)
            }
            .font(.callout)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }
}

private struct EndedBar: View {
    let model: AppModel
    let session: TerminalSession
    let code: Int32?

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                Image(systemName: "bolt.horizontal.circle").foregroundStyle(.secondary)
                // ssh itself ends with 255, everything else is from the server.
                Text(session.isLocal ? "The shell ended." : code == nil || code == 255 ? "The connection ended." : "The session ended with exit code \(code!).")
                Spacer()
                Button("Close") { model.terminals.close(session) }.glassButton()
                Button(session.isLocal ? "Open Again" : "Reconnect") { model.openAgain(session) }.glassButton(prominent: true)
            }
            .font(.callout)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }
}

/// Puts a session's view on the page. The view itself belongs to the session and outlives this.
private struct TerminalArea: NSViewRepresentable {
    let screen: TerminalScreen

    func makeNSView(context: Context) -> Holder { Holder(screen) }
    func updateNSView(_ holder: Holder, context: Context) {}

    final class Holder: NSView {
        private let screen: TerminalScreen

        init(_ screen: TerminalScreen) {
            self.screen = screen
            super.init(frame: .zero)
            addSubview(screen.view)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            // The server would redraw everything for a size that only exists while the page appears.
            if screen.view.superview === self, bounds.width > 60, bounds.height > 40 { screen.view.frame = bounds }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            screen.applyColors(effectiveAppearance)
            Task { screen.focus() }
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            screen.applyColors(effectiveAppearance)
        }
    }
}
