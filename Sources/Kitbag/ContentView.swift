// Adapted from OpenBoard (MIT License), commit bd2587e. See THIRD_PARTY_NOTICES.md.

import SwiftUI

/// The window: the sidebar and the page side by side on one themed background, with the page on a
/// rounded card. There is no title bar; the traffic lights sit over the sidebar.
struct ContentView: View {
    @Bindable var model: AppModel
    @AppStorage(SettingKey.sidebarWidth) private var sidebarWidth = Sidebar.defaultWidth
    @AppStorage(SettingKey.pageFrame) private var showsFrame = true
    @AppStorage(SettingKey.pageFrameWidth) private var frameWidth = PageFrame.defaultWidth
    @AppStorage(SettingKey.pageCornerRadius) private var cornerRadius = PageFrame.defaultCornerRadius
    @AppStorage(SettingKey.pageFrameInFullScreen) private var inFullScreen: FullScreenFrame = .keep
    @AppStorage(SettingKey.sidebarAutoHides) private var autoHides = true
    @Environment(\.undoManager) private var undoManager
    @Environment(\.openWindow) private var openWindow
    @ViewState private var isPeeking = false
    /// The peeking sidebar is settling into place after Show Sidebar.
    @ViewState private var isDocking = false

    private var inset: CGFloat {
        guard showsFrame, !(model.isFullScreen && inFullScreen == .hide) else { return 0 }
        return frameWidth.clamped(to: PageFrame.widths)
    }

    var body: some View {
        let inset = inset
        let width = sidebarWidth.clamped(to: Sidebar.widths)
        ZStack(alignment: .leading) {
            HStack(spacing: 0) {
                if model.isSidebarVisible {
                    SidebarView(model: model)
                        .frame(width: width)
                        .overlay(alignment: .trailing) {
                            ResizeHandle(width: $sidebarWidth, widths: Sidebar.widths, verticalInset: inset + cornerRadius)
                                .offset(x: inset + ResizeHandle.hitWidth / 2)
                        }
                        .transition(isPeeking ? .identity : .move(edge: .leading))
                        .zIndex(1)
                }
                PageCard(model: model, inset: inset, cornerRadius: cornerRadius)
            }
            if isPeeking {
                PeekingSidebar(model: model, width: width, cornerRadius: cornerRadius, isDocking: isDocking) {
                    if !isDocking { isPeeking = false }
                }
                .transition(.move(edge: .leading).combined(with: .opacity))
                .zIndex(2)
            } else if !model.isSidebarVisible && autoHides {
                // Pointing at the left edge slides the sidebar in.
                Color.clear
                    .frame(width: 6)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onHover { if $0 { isPeeking = true } }
            }
            if let y = model.fullScreenLightsY {
                FullScreenLights(y: y)
                    .transition(.opacity)
                    .zIndex(3)
            }
        }
        .overlay {
            if model.isSearching { SearchPalette(model: model).transition(.opacity) }
        }
        .animation(.easeOut(duration: 0.12), value: model.isSearching)
        .animation(.easeOut(duration: 0.15), value: model.fullScreenLightsY)
        .animation(.snappy(duration: 0.22), value: isPeeking)
        .onChange(of: model.isSidebarVisible) { _, isVisible in
            if isVisible && isPeeking {
                dockPeekingSidebar()
            } else {
                isPeeking = false
                isDocking = false
            }
        }
        .background(WindowControls(isHidden: !model.isSidebarVisible && !isPeeking && !model.isFullScreen))
        .background(MainWindowSetup { model.fullScreenLightsY = $0 })
        .background { WindowBackground(model: model) }
        .ignoresSafeArea()
        .focusedSceneValue(\.menuState, MenuState(model))
        .onChange(of: MenuState(model), initial: true) { MenuState.refreshMenus() }
        .onChange(of: undoManager, initial: true) { model.undoManager = undoManager }
        .onAppear { model.openWindow = {
                NSApp.setActivationPolicy(.regular)
                openWindow(id: "main")
                NSApp.activate()
            } }
        .sheet(item: $model.sheet) { sheet in
            switch sheet {
            case .newHost: NewHostSheet(model: model)
            case .googleCloud: GoogleCloudSheet(model: model)
            case .tailscale: TailscaleSheet(model: model)
            case .review: ReviewSheet(model: model)
            case .backups: BackupsSheet(model: model)
            }
        }
        .sheet(item: Bindable(model.snippets).sending) { SendSheet(model: model, sending: $0) }
        .modifier(NamePromptAlert(model: model))
        .modifier(PassphrasePrompt(model: model))
        .modifier(SecretQuestions(vault: model.vault))
        .modifier(LoginQuestions(vault: model.vault))
        .task { await model.vault.refresh() }
        .task { await model.reload() }
        // Catches what the file watcher can't see, such as the old app being opened.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.reload() }
            Task { await model.vault.syncIfOld() }
        }
        .alert(model.notice?.title ?? "", isPresented: Binding { model.notice != nil } set: { if !$0 { model.notice = nil } }, presenting: model.notice) { _ in
            Button("OK") {}
        } message: { Text($0.message) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { _ in
            model.isFullScreen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { _ in
            model.isFullScreen = false
        }
    }

    /// Moves the peeking sidebar onto the place of the one beside the page, then swaps them unseen.
    private func dockPeekingSidebar() {
        withAnimation(.snappy(duration: 0.28)) { isDocking = true }
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard isDocking else { return }
            var swap = Transaction()
            swap.disablesAnimations = true
            withTransaction(swap) {
                isPeeking = false
                isDocking = false
            }
        }
    }
}

private struct NamePromptAlert: ViewModifier {
    @Bindable var model: AppModel
    @ViewState private var text = ""

    func body(content: Content) -> some View {
        content.alert(model.prompt?.title ?? "", isPresented: Binding { model.prompt != nil } set: { if !$0 { model.prompt = nil } }, presenting: model.prompt) { prompt in
            TextField(prompt.example, text: $text)
            Button(prompt.action) { prompt.perform(text.trimmingCharacters(in: .whitespaces)) }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: model.prompt?.id) { text = model.prompt?.text ?? "" }
    }
}

/// The page on a rounded card inset by the frame width.
private struct PageCard: View {
    let model: AppModel
    let inset: CGFloat
    let cornerRadius: Double
    @AppStorage(SettingKey.themeTint) private var tint: ThemeTint = .window

    var body: some View {
        let card = RoundedRectangle(cornerRadius: inset > 0 ? cornerRadius.clamped(to: PageFrame.cornerRadii) : 0, style: .continuous)
        PageView(model: model)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                ZStack {
                    Color(nsColor: .windowBackgroundColor)
                    if tint == .window { PagerBackground(model: model, isWash: true) }
                }
            }
            .clipShape(card)
            .overlay {
                if inset > 0 { card.strokeBorder(.separator.opacity(0.7), lineWidth: 0.5) }
            }
            .shadow(color: .black.opacity(inset > 0 ? 0.12 : 0), radius: 2, y: 1)
            .padding(inset)
    }
}
