import AgentAccess
import AppKit
import SwiftUI

/// Floats over every app without taking the keyboard, so that nothing typed elsewhere answers the question.
final class ApprovalPanel: NSPanel {
    init(agents: AgentsModel) {
        super.init(contentRect: .zero, styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: true)
        title = "Agent Request"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let hosting = NSHostingController(rootView: ApprovalQuestion(agents: agents).modifier(Themed()))
        hosting.sizingOptions = .preferredContentSize
        // No empty strip where the title would be.
        hosting.safeAreaRegions = []
        contentViewController = hosting
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func show() {
        guard !isVisible else { return }
        layoutIfNeeded()
        if let screen = NSScreen.main?.visibleFrame { setFrameOrigin(NSPoint(x: screen.midX - frame.width / 2, y: screen.midY - frame.height / 2 + screen.height / 8)) }
        orderFrontRegardless()
    }
}

private struct ApprovalQuestion: View {
    let agents: AgentsModel

    var body: some View {
        if let approval = agents.current { ApprovalView(agents: agents, approval: approval).id(approval.id) } else { Color.clear.frame(width: 460, height: 200) }
    }
}

private struct ApprovalView: View {
    let agents: AgentsModel
    let approval: Approval
    @ViewState private var isRemembered = false
    /// Not in the first moment, when a click may have been meant for something else.
    @ViewState private var isReady = false
    @ViewState private var isReadToTheEnd = false

    private var title: String {
        switch approval.kind {
        case .run: "An agent wants to use a secret"
        case .read: "An agent wants to read a secret"
        case .add: "An agent wants to add a secret"
        case .runOnHost(let target, _, _): "An agent wants to use “\(target.alias)”"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: SidebarPage.agents.symbol).font(.title2).foregroundStyle(.tint).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Text("Calls itself “\(approval.client)” (not verified)").font(.callout).foregroundStyle(.secondary)
                }
            }
            switch approval.kind {
            case .run(let command):
                CommandText(line: command.line, isReadToTheEnd: $isReadToTheEnd)
                part("In the folder") { Text((command.folder as NSString).abbreviatingWithTildeInPath) }
                part(command.variables.count == 1 ? "With this secret" : "With these secrets") {
                    ForEach(command.variables, id: \.name) { Text("\($0.name) ← \($0.secret.description)") }
                }
                remember
            case .runOnHost(let target, let line, let keys):
                CommandText(line: line, isReadToTheEnd: $isReadToTheEnd)
                part("On the server") { Text(target.address) }
                if !target.hops.isEmpty { part("Going through") { Text(target.hops.joined(separator: ", ")) } }
                if !target.programs.isEmpty { part("ssh starts this on your Mac to get there") { ForEach(target.programs, id: \.self) { Text($0) } } }
                if !keys.isEmpty { part(keys.count == 1 ? "Signing in with the vault’s key" : "Signing in with the vault’s keys") { Text(keys.joined(separator: ", ")) } }
                remember
            case .read(let reference):
                part("Secret") { Text(reference.description) }
                Label("The agent gets the value itself. It becomes part of the conversation, which is sent to the company that runs the agent.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            case .add(let path, let given, let random):
                part("New secret") { Text(path) }
                if !given.isEmpty { part("With values from the agent") { Text(given.joined(separator: ", ")) } }
                if !random.isEmpty { part("With random values that the agent won’t see") { Text(random.joined(separator: ", ")) } }
            }
            HStack {
                if agents.waitingCount > 0 { Text("\(agents.waitingCount) more waiting").font(.callout).foregroundStyle(.secondary) }
                Spacer()
                Button("Deny") { agents.deny(approval) }.keyboardShortcut(.cancelAction)
                Button(UserCheck.hasTouchID ? "Allow with Touch ID" : "Allow with Password…") { agents.allow(approval, remember: isRemembered) }
                    .disabled(needsReading || agents.isChecking)
                    .help(needsReading ? "Scroll to the end of the command first" : "")
            }
            .disabled(!isReady)
        }
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
        .padding(20)
        .frame(width: 480)
        .task {
            try? await Task.sleep(for: .milliseconds(700))
            isReady = true
        }
    }

    private var needsReading: Bool {
        switch approval.kind {
        case .run, .runOnHost: !isReadToTheEnd
        case .read, .add: false
        }
    }

    private var remember: some View {
        VStack(alignment: .leading, spacing: 3) {
            Toggle("Remember this exact request for 1 hour", isOn: $isRemembered)
            Text("It then runs without asking, until the vault locks. If it starts a script, that script can change meanwhile.").font(.caption).foregroundStyle(.secondary).padding(.leading, 20)
        }
    }

    private func part(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) { content() }.font(.callout.monospaced())
        }
    }
}

/// All of the command. One that doesn't fit has to be scrolled to its end before it can be allowed.
private struct CommandText: View {
    let line: String
    @Binding var isReadToTheEnd: Bool
    @ViewState private var height: CGFloat = 0
    private static let shown: CGFloat = 220

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ScrollView {
                Text(line).font(.callout.monospaced()).frame(maxWidth: .infinity, alignment: .leading).padding(10)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            }
            .frame(height: min(max(height, 36), Self.shown))
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary.opacity(0.5)))
            .onScrollGeometryChange(for: Bool.self) { $0.contentSize.height > 0 && $0.visibleRect.maxY >= $0.contentSize.height - 4 } action: { _, isAtEnd in
                if isAtEnd, height > 0 { isReadToTheEnd = true }
            }
            .accessibilityLabel("Command")
            if height > Self.shown, !isReadToTheEnd { Label("There is more. Scroll to the end to allow it.", systemImage: "arrow.down").font(.caption).foregroundStyle(.orange) }
        }
        .onChange(of: height) { if height > 0, height <= Self.shown { isReadToTheEnd = true } }
    }
}
