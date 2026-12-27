import SSHConfigKit
import SwiftUI

/// The servers whose keys ssh trusts, with a way to forget one.
struct KnownHostsPage: View {
    let model: AppModel
    @ViewState private var servers: [Server]?
    @ViewState private var failure: String?
    @ViewState private var removing: Server?

    /// All keys under the same names in one file.
    struct Server: Identifiable, Sendable {
        let file: KnownHostsFile
        let entries: [KnownHostsFile.Entry]
        /// The hosts of the config that use it.
        let hosts: [String]

        var id: String { "\(file.path):\(entries[0].line)" }
        var title: String { entries[0].isHashed ? "Hidden name" : entries[0].names.joined(separator: ", ") }

        func matches(_ filter: String) -> Bool {
            filter.isEmpty || !entries[0].isHashed && title.localizedCaseInsensitiveContains(filter) || hosts.contains { $0.localizedCaseInsensitiveContains(filter) }
                || entries.contains { $0.fingerprint.contains(filter) || $0.matches(filter) }
        }
    }

    var body: some View {
        let filter = model.filter.trimmingCharacters(in: .whitespaces), shown = servers?.filter { $0.matches(filter) } ?? []
        Group {
            if let failure {
                ContentUnavailableView("Can’t Read known_hosts", systemImage: "exclamationmark.triangle", description: Text(failure))
            } else if let servers, shown.isEmpty {
                ContentUnavailableView(servers.isEmpty ? "No Known Hosts" : "No Matches", systemImage: "checkmark.shield",
                                       description: Text(servers.isEmpty ? "ssh adds a server here after you accept its key." : "To find a hidden name, type it in full."))
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(shown) { row($0) }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: "\(model.refreshCount) \(model.inventory?.config.files.hashValue ?? 0)", load)
        .confirmationDialog("Forget \(removing.map { $0.entries[0].isHashed ? "this server" : "“\($0.title)”" } ?? "")?", isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, presenting: removing) { server in
            Button("Forget", role: .destructive) { model.forget(server.entries, in: server.file) }
        } message: { _ in
            Text("ssh will ask about its key the next time you connect. Do this when a server was reinstalled. A copy of the file is kept first.")
        }
    }

    private func row(_ server: Server) -> some View {
        let isLocked = model.isManaged(server.file.path), entry = server.entries[0]
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(server.title).foregroundStyle(entry.isHashed ? .secondary : .primary).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                    if entry.marker == "@revoked" { Chip { Text("Revoked") } }
                    if entry.marker == "@cert-authority" { Chip { Text("Certificate authority") } }
                }
                Text(server.entries.map { "\(KnownHostsFile.title(ofKeyType: $0.keyType)) \($0.fingerprint)" }.joined(separator: "\n"))
                    .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                if !server.hosts.isEmpty { Text("Used by \(server.hosts.joined(separator: ", "))").font(.caption).foregroundStyle(.secondary) }
                if server.file.path != "\(model.home)/.ssh/known_hosts" { Text(model.short(server.file.path)).font(.caption).foregroundStyle(.tertiary) }
            }
            Spacer(minLength: 0)
            Button("Forget…") { removing = server }.buttonStyle(.link).disabled(isLocked)
                .accessibilityLabel("Forget \(server.title)")
                .help(isLocked ? "A script writes this file" : "Remove its keys from known_hosts")
        }
        .optionRow(isLast: false)
    }

    @Sendable private func load() async {
        guard let inventory = model.inventory else { return }
        let places = inventory.hosts.filter { !$0.isDisabled }.map { (alias: $0.alias, place: model.hostKeyPlace(of: $0)) }
        let standard = "\(model.home)/.ssh/known_hosts"
        do {
            servers = try await Task.detached {
                let paths = [standard] + Set(places.flatMap(\.place.files)).subtracting([standard]).sorted()
                return try paths.flatMap { path -> [Server] in
                    guard let file = try KnownHostsFile(path: path) else { return [] }
                    let users = places.filter { $0.place.files.contains(path) }
                    var order: [[String]] = [], groups: [[String]: [KnownHostsFile.Entry]] = [:]
                    for entry in file.entries {
                        let key = entry.names + [entry.marker ?? ""]
                        if groups[key] == nil { order.append(key) }
                        groups[key, default: []].append(entry)
                    }
                    return order.map { key in
                        let entries = groups[key]!
                        return Server(file: file, entries: entries, hosts: users.filter { entries[0].matches($0.place.name) }.map(\.alias))
                    }
                }
            }.value
            failure = nil
        } catch { failure = model.explain(error) }
    }
}
