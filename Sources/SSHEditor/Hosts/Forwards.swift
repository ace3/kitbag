import SSHConfigKit
import SwiftUI

/// The three kinds of port forwarding, each in plain words.
enum ForwardKind: String, CaseIterable, Identifiable {
    case local = "LocalForward", remote = "RemoteForward", dynamic = "DynamicForward"

    var id: Self { self }
    var key: String { rawValue.lowercased() }

    var title: String {
        switch self {
        case .local: "This Mac → server"
        case .remote: "Server → this Mac"
        case .dynamic: "SOCKS proxy"
        }
    }

    var help: String {
        switch self {
        case .local: "Opens a port on this Mac that leads to an address the server can reach."
        case .remote: "Opens a port on the server that leads to an address this Mac can reach."
        case .dynamic: "Opens a proxy on this Mac that goes out through the server."
        }
    }

    static func of(_ key: String) -> ForwardKind? { allCases.first { $0.key == key } }
}

/// A forward as the port that is opened and the address it leads to.
struct ForwardRow: View {
    let kind: ForwardKind
    var text = ""
    let isLocked: Bool
    /// Returns whether the value was accepted.
    let commit: (String) -> Bool
    let remove: () -> Void
    /// The halves of a forward that isn't complete yet.
    @ViewState private var port = ""
    @ViewState private var target = ""

    var body: some View {
        let parts = text.split(whereSeparator: \.isWhitespace).map(String.init), isNew = text.isEmpty
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(kind.title).help(kind.help)
                Spacer(minLength: 0)
                if !isLocked { Button("Remove", systemImage: "minus.circle", action: remove).help("Remove this forward").labelStyle(.iconOnly).buttonStyle(.borderless) }
            }
            if isLocked {
                Text(parts.joined(separator: " → ")).foregroundStyle(.secondary).textSelection(.enabled)
            } else if parts.count > 2 || (kind == .local && parts.count == 1) {
                // A form this app doesn't take apart, such as a socket path with spaces.
                EditField(value: text, label: kind.rawValue, alignment: .left, onCommit: commit)
            } else {
                HStack(spacing: 8) {
                    EditField(value: isNew ? port : parts[0], placeholder: kind == .dynamic ? "1080" : "8080", label: "Port to open", alignment: .left, focusesOnAppear: isNew) { value in
                        port = value
                        return save(value, isNew ? target : parts.count > 1 ? parts[1] : "")
                    }
                    .frame(width: 110)
                    if kind != .dynamic {
                        Image(systemName: "arrow.right").foregroundStyle(.tertiary).accessibilityHidden(true)
                        EditField(value: isNew ? target : parts.count > 1 ? parts[1] : "", placeholder: "localhost:80", label: "Leads to", alignment: .left) { value in
                            target = value
                            return save(isNew ? port : parts[0], value)
                        }
                    }
                }
            }
            if isNew { Text(kind.help).font(.caption).foregroundStyle(.secondary) }
        }
        .optionRow(isLast: false)
    }

    private func save(_ port: String, _ target: String) -> Bool {
        // A new one is kept once both halves are there.
        if text.isEmpty, port.isEmpty || (kind != .dynamic && target.isEmpty) { return true }
        guard !port.isEmpty else { return false }
        return commit(kind == .dynamic || target.isEmpty ? port : "\(port) \(target)")
    }
}
