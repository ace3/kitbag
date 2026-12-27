import SSHRuntime
import SwiftUI

/// The private keys in ~/.ssh and those hosts name, with what is wrong with them.
struct KeysPage: View {
    let model: AppModel
    @ViewState private var keys: [SSHKey]?

    var body: some View {
        Group {
            if let keys, keys.isEmpty {
                ContentUnavailableView("No Keys", systemImage: "key", description: Text("There are no private keys in ~/.ssh, and no host names one."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(keys ?? []) { KeyCard(model: model, key: $0) }
                    }
                    .frame(maxWidth: 760)
                    .padding(20)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        // Again after an edit, which may name another key.
        .task(id: "\(model.refreshCount) \(model.inventory?.hosts.map(\.keyFiles).hashValue ?? 0)") {
            guard let inventory = model.inventory else { return }
            // Originals of vault keys stay listed until they are gone, wherever they are.
            let originals = Array(model.vault.origins.keys)
            keys = await Task.detached { await KeyList.find(inventory, also: originals) }.value
        }
    }
}

private struct KeyCard: View {
    let model: AppModel
    let key: SSHKey
    @ViewState private var isTrashing = false

    /// The way of a key into the vault, one step at a time.
    @ViewBuilder private var vaultStep: some View {
        if let item = model.vault.item(for: key) {
            if !key.hosts.isEmpty {
                Button("Use the Vault’s Copy in \(key.hosts.count) \(key.hosts.count == 1 ? "Host" : "Hosts")") { model.useVaultKey(item, insteadOf: key.path) }
            } else if !model.isKeyFileNamed(key.path) {
                Button("Move Original to Trash…") { isTrashing = true }
                    .confirmationDialog("Move “\((key.path as NSString).lastPathComponent)” to the Trash?", isPresented: $isTrashing) {
                        Button("Move to Trash", role: .destructive) { model.vault.trashOriginal(key.path, of: item); model.refresh() }
                    } message: { Text("The vault has the same key and no host names this file any more. Other programs might. Anyone can still read the file until you empty the Trash.") }
            } else {
                Text("In the vault. Save your changes to go on.").foregroundStyle(.secondary)
            }
        } else if key.problems.first != "The file doesn’t exist." {
            Button("Add to Vault") { model.addToVault([key.path]) }
        }
    }

    var body: some View {
        let facts = [key.type.map { type in key.bits.map { "\(type), \($0) bits" } ?? type }, key.hasPassphrase.map { $0 ? "Has a passphrase" : "No passphrase" }, key.isInAgent ? "In the agent" : nil, key.comment]
        GlassGroup {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: key.problems.isEmpty ? "key.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 15)).foregroundStyle(key.problems.isEmpty ? Color.secondary : .orange).frame(width: 20).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(model.short(key.path)).font(.headline)
                    if facts.contains(where: { $0 != nil }) { Text(facts.compactMap { $0 }.joined(separator: " · ")) }
                    if let fingerprint = key.fingerprint { Text(fingerprint).font(.caption.monospaced()).foregroundStyle(.secondary) }
                    ForEach(key.problems, id: \.self) { Text($0).foregroundStyle(.orange) }
                    Text(key.hosts.isEmpty ? "No host names this key." : "Used by \(key.hosts.count) \(key.hosts.count == 1 ? "host" : "hosts")").foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        vaultStep.buttonStyle(.link)
                        if key.fingerprint != nil { Button("Copy Public Key") { model.copyPublicKey(key) }.buttonStyle(.link) }
                        if key.type != nil { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: key.path)]) }.buttonStyle(.link) }
                        if !key.hosts.isEmpty {
                            Menu("Show Host") {
                                ForEach(key.hosts, id: \.self) { name in Button(name) { model.host(named: name).map(model.show) } }
                            }
                            .menuStyle(.button).buttonStyle(.borderless).fixedSize()
                        }
                    }
                }
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
        }
    }
}
