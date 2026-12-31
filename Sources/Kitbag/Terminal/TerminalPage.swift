import Panes
import SSHRuntime
import SwiftUI

/// The connections open in the app.
struct TerminalPage: View {
    let model: AppModel

    var body: some View {
        let group = model.terminals.main
        if group.selectedTab != nil { TerminalTabs(model: model, group: group) } else {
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

/// The tabs of a window, and the panes of the open one.
struct TerminalTabs: View {
    let model: AppModel
    let group: TerminalGroup

    var body: some View {
        if let tab = group.selectedTab, let session = group.selected {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    ScrollView(.horizontal) {
                        HStack(spacing: 4) {
                            ForEach(group.tabs) { TabButton(terminals: model.terminals, group: group, tab: $0, isSelected: $0.id == tab.id) }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                    }
                    .scrollIndicators(.never)
                    Button("New Tab on This Mac", systemImage: "plus") { model.openLocalTerminal(at: .newTab(isQuick: group.isQuick)) }
                        .labelStyle(.iconOnly).glassButton(circle: true)
                        .help("New tab on this Mac (⌥⌘T)")
                    Button("Split Right", systemImage: "rectangle.split.2x1") { model.splitTerminal(.across, in: group) }
                        .labelStyle(.iconOnly).glassButton(circle: true)
                        .help("Split to the right (⌘D)")
                    Button("Split Down", systemImage: "rectangle.split.1x2") { model.splitTerminal(.down, in: group) }
                        .labelStyle(.iconOnly).glassButton(circle: true)
                        .help("Split downward (⇧⌘D)")
                    Button(session.isLocal ? "Stop Program" : "Disconnect", systemImage: "bolt.slash") { model.terminals.disconnect(session) }
                        .labelStyle(.iconOnly).glassButton(circle: true)
                        .disabled(!session.canDisconnect)
                        .help(session.isLocal ? "Stop \(session.program ?? "the program that runs here"), also when it no longer reacts (⌃⌘.)" : "Disconnect from \(session.alias), also when it no longer answers (⌃⌘.)")
                    SnippetPickerButton(model: model, group: group, session: session).padding(.trailing, 12)
                }
                .controlSize(.small)
                Divider()
                PaneArea(model: model, group: group, tab: tab).id(tab.id)
            }
            .task {
                while !Task.isCancelled {
                    if !group.isQuick || model.quickTerminal.isVisible { model.terminals.updatePlaces(in: group) }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
    }
}

private struct TabButton: View {
    let terminals: TerminalsModel
    let group: TerminalGroup
    let tab: TerminalTab
    let isSelected: Bool

    var body: some View {
        if let session = group.session(tab.focusedID) {
            let count = tab.panes.ids.count, hasNotice = group.sessions(in: tab).contains(where: \.hasNotice), isRunning = group.sessions(in: tab).contains { $0.phase == .running }
            HStack(spacing: 6) {
                Button { group.selectedTabID = tab.id } label: {
                    HStack(spacing: 6) {
                        Circle().fill(isRunning ? Color.green : Color.secondary).frame(width: 7, height: 7)
                        SessionName(session: session).frame(maxWidth: 220).fixedSize()
                        if hasNotice { NoticeDot() }
                        if count > 1 { Text("\(count)").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 5).background(.quaternary, in: Capsule()).help("\(count) panes") }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(session.alias), \(isRunning ? "open" : "ended")\(count > 1 ? ", \(count) panes" : "")\(hasNotice ? ", new notification" : "")")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                Button("Close \(session.alias)", systemImage: "xmark") { terminals.close(tab, in: group) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .foregroundStyle(.secondary)
                    .help(count > 1 ? "Close the tab with its \(count) panes" : "Close (⌘W)")
            }
            .font(.callout)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(isSelected ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
    }
}

/// A program there sent a notification.
private struct NoticeDot: View {
    var body: some View { Circle().fill(.orange).frame(width: 7, height: 7).help("A program here sent a notification").accessibilityLabel("New notification") }
}

private struct SessionName: View {
    let session: TerminalSession

    var body: some View {
        HStack(spacing: 6) {
            Text(session.alias).fontWeight(.medium)
            let detail = session.task?.title ?? (session.title.isEmpty ? session.place : session.title)
            if !detail.isEmpty { Text(detail).foregroundStyle(.secondary).truncationMode(.middle) }
        }
        .lineLimit(1)
    }
}

// MARK: Panes

private struct PaneArea: View {
    let model: AppModel
    let group: TerminalGroup
    let tab: TerminalTab
    private static let space = "panes"

    var body: some View {
        GeometryReader { area in
            let layout = tab.panes.layout(in: CGRect(origin: .zero, size: area.size), gap: 1)
            ZStack(alignment: .topLeading) {
                ForEach(layout.panes) { place in
                    if let session = group.session(place.id) {
                        Pane(model: model, group: group, tab: tab, session: session, isAlone: layout.panes.count == 1)
                            .frame(width: place.frame.width, height: place.frame.height)
                            .clipped()
                            .offset(x: place.frame.minX, y: place.frame.minY)
                    }
                }
                ForEach(layout.dividers) { divider in
                    let isAcross = divider.axis == .across
                    Rectangle().fill(.separator)
                        .frame(width: divider.frame.width, height: divider.frame.height)
                        .overlay {
                            Color.clear
                                .frame(width: isAcross ? 9 : divider.frame.width, height: isAcross ? divider.frame.height : 9)
                                .contentShape(Rectangle())
                                .pointerStyle(isAcross ? .columnResize : .rowResize)
                                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.space)).onChanged { tab.panes.move(divider, to: $0.location) })
                                .onTapGesture(count: 2) { tab.panes.even(divider) }
                                .help("Drag to resize, double-click for equal halves")
                        }
                        .offset(x: divider.frame.minX, y: divider.frame.minY)
                }
            }
            .coordinateSpace(.named(Self.space))
        }
        .background(Color(nsColor: .textBackgroundColor))
    }
}

private struct Pane: View {
    let model: AppModel
    let group: TerminalGroup
    let tab: TerminalTab
    let session: TerminalSession
    let isAlone: Bool

    var body: some View {
        let isFocused = tab.focusedID == session.id
        VStack(spacing: 0) {
            if !isAlone {
                HStack(spacing: 6) {
                    Circle().fill(session.phase == .running ? Color.green : Color.secondary).frame(width: 6, height: 6)
                    SessionName(session: session)
                    if session.hasNotice { NoticeDot() }
                    Spacer(minLength: 4)
                    Button("Close pane \(session.alias)", systemImage: "xmark") { model.terminals.close(session) }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).controlSize(.small).foregroundStyle(.secondary)
                        .help(isFocused ? "Close this pane (⌘W)" : "Close this pane")
                }
                .font(.caption)
                .padding(.horizontal, 10)
                .frame(height: 22)
                .background(isFocused ? AnyShapeStyle(.tint.opacity(0.18)) : AnyShapeStyle(.quaternary.opacity(0.5)))
                .contentShape(Rectangle())
                .onTapGesture { group.select(session) }
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(isFocused ? .isSelected : [])
            }
            TerminalArea(screen: session.screen, takesFocus: { tab.focusedID == session.id }, onFocus: { if tab.focusedID != session.id { tab.focusedID = session.id } }, onShow: { model.terminals.noticeSeen() })
                .id(session.screenID)
                .padding(isAlone ? 8 : 6)
                .overlay { if !isFocused { Color(nsColor: .textBackgroundColor).opacity(0.35).allowsHitTesting(false) } }
            if session.phase == .running, let waiting = session.waiting { WaitingBar(session: session, waiting: waiting) }
            if case .ended(let code) = session.phase { EndedBar(model: model, session: session, code: code) }
        }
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
                Text(session.isLocal ? "The shell ended." : code == nil || code == 255 ? "The connection ended." : "The session ended with exit code \(code!).").lineLimit(2)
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
    /// Asked when it appears: of several panes only one can take the keys.
    let takesFocus: () -> Bool
    let onFocus: () -> Void
    let onShow: () -> Void

    func makeNSView(context: Context) -> Holder { Holder(screen, takesFocus, onFocus, onShow) }
    func updateNSView(_ holder: Holder, context: Context) {}

    final class Holder: NSView {
        private let screen: TerminalScreen
        private let takesFocus: () -> Bool
        private let onFocus: () -> Void
        private let onShow: () -> Void
        private var focus: NSKeyValueObservation?

        init(_ screen: TerminalScreen, _ takesFocus: @escaping () -> Bool, _ onFocus: @escaping () -> Void, _ onShow: @escaping () -> Void) {
            (self.screen, self.takesFocus, self.onFocus, self.onShow) = (screen, takesFocus, onFocus, onShow)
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
            // SwiftTerm doesn't say when a click gives it the keys, but the window does.
            focus = window?.observe(\.firstResponder) { [weak self] window, _ in
                MainActor.assumeIsolated {
                    guard let self, let view = window.firstResponder as? NSView, view.isDescendant(of: self.screen.view) else { return }
                    self.onFocus()
                }
            }
            guard window != nil else { return }
            screen.applyColors(effectiveAppearance)
            Task {
                if takesFocus() { screen.focus() }
                onShow()
            }
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            screen.applyColors(effectiveAppearance)
        }
    }
}
