import Snippets
import SSHConfigKit
import SwiftUI

/// Fills in a snippet, then copies it or gives it to a connection.
struct SendSheet: View {
    enum Target: Hashable { case session(UUID), host(String) }

    let model: AppModel
    let sending: SnippetsModel.Sending
    @Environment(\.dismiss) private var dismiss
    @ViewState private var target: Target?
    /// Only what was typed. The rest follows the host.
    @ViewState private var typed: [String: String] = [:]
    @ViewState private var runs = false

    var body: some View {
        let fillIns = FillIn.all(in: sending.code), code = FillIn.fill(sending.code, with: values(fillIns)), text = TerminalInput.visible(code)
        let sessions = model.terminals.sessions.filter { $0.phase == .running }, hosts = model.fileHosts
        VStack(alignment: .leading, spacing: 16) {
            Text(sending.title).font(.title3.weight(.semibold)).lineLimit(1)
            GlassGroup {
                VStack(spacing: 0) {
                    HStack {
                        Text("Send to")
                        Spacer()
                        Picker("Send to", selection: $target) {
                            Text("Nowhere yet").tag(Target?.none)
                            if !sessions.isEmpty { Section("Open connections") { ForEach(sessions) { Text(name(of: $0, in: sessions)).tag(Target?.some(.session($0.id))) } } }
                            if !hosts.isEmpty { Section("Connect first") { ForEach(hosts, id: \.self) { Text($0).tag(Target?.some(.host($0))) } } }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    .optionRow(isLast: fillIns.isEmpty)
                    ForEach(fillIns) { fillIn in
                        HStack {
                            Text(fillIn.name)
                            TextField(fillIn.name, text: Binding { typed[fillIn.name] ?? preset(fillIn) } set: { typed[fillIn.name] = $0 }, prompt: Text("Value"))
                                .textFieldStyle(.plain).multilineTextAlignment(.trailing).labelsHidden().autocorrectionDisabled().accessibilityLabel(fillIn.name)
                        }
                        .optionRow(isLast: fillIn.id == fillIns.last?.id)
                    }
                }
            }
            GlassGroup {
                ScrollView {
                    Text(text).font(.callout.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }
                .frame(height: min(max(CGFloat(text.utf8.count { $0 == 0x0A } + 1) * 16 + 24, 60), 260))
                .accessibilityLabel("What is sent")
            }
            VStack(alignment: .leading, spacing: 6) {
                Toggle("Press Return after it, which runs it", isOn: $runs)
                if text.contains("\n"), session?.screen.waitsWithPastes == false {
                    Label("This connection doesn’t hold back pasted lines: all but the last run as soon as they are sent.", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                } else if case .host = target {
                    Text("The connection opens first. Send it from there once the server is ready.").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    dismiss()
                }
                Button("Send") { send(code) }.keyboardShortcut(.defaultAction).disabled(target == nil || text.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            runs = sending.runs
            let selected = model.terminals.selected
            if selected?.phase == .running { target = selected.map { .session($0.id) } } else if let host = model.selectedHost, hosts.contains(host.alias) { target = .host(host.alias) }
        }
    }

    private var session: TerminalSession? { if case .session(let id) = target { model.terminals.sessions.first { $0.id == id } } else { nil } }

    private func name(of session: TerminalSession, in sessions: [TerminalSession]) -> String {
        let same = sessions.filter { $0.alias == session.alias }
        guard same.count > 1, let index = same.firstIndex(where: { $0.id == session.id }) else { return session.alias }
        return "\(session.alias), tab \(index + 1)"
    }

    private func values(_ fillIns: [FillIn]) -> [String: String] { Dictionary(uniqueKeysWithValues: fillIns.map { ($0.name, typed[$0.name] ?? preset($0)) }) }

    /// A few names mean the host it goes to, unless the snippet says otherwise.
    private func preset(_ fillIn: FillIn) -> String {
        guard fillIn.preset.isEmpty else { return fillIn.preset }
        let alias: String? = switch target {
        case .session: session?.alias
        case .host(let alias): alias
        case nil: nil
        }
        guard let host = alias.flatMap(model.host(named:)) else { return "" }
        return switch fillIn.name {
        case "host": host.address
        case "alias": host.alias
        case "user": host.user ?? ""
        case "port": host.port ?? "22"
        default: ""
        }
    }

    private func send(_ code: String) {
        dismiss()
        switch target {
        case .session:
            guard let session, session.phase == .running else { return }
            session.screen.insert(code, runs: runs)
            model.terminals.selectedID = session.id
            model.page = .terminal
            session.screen.focus()
        case .host(let alias): model.openTerminal(alias, waiting: .init(title: sending.title, code: code, runs: runs))
        case nil: break
        }
    }
}
