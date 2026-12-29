import SSHRuntime
import SwiftUI

/// Picks devices from Tailscale's list and adds them as hosts.
struct TailscaleSheet: View {
    let model: AppModel
    @ViewState private var isInstalled = true
    @ViewState private var devices: [Tailscale.Device]?
    @ViewState private var chosen: Set<String> = []
    @ViewState private var user = ""
    @ViewState private var group: String?
    @ViewState private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Hosts From Tailscale").font(.title3.weight(.semibold))
            if !isInstalled {
                Text("Kitbag reads the list from Tailscale on this Mac, which isn’t installed.")
                Link("Install Tailscale", destination: URL(string: "https://tailscale.com/download/mac")!)
            } else {
                List(devices ?? []) { device in
                    let isThere = isThere(device)
                    Toggle(isOn: Binding { chosen.contains(device.id) } set: { if $0 { chosen.insert(device.id) } else { chosen.remove(device.id) } }) {
                        HStack {
                            Text(device.name)
                            Spacer()
                            Text(([isThere ? "Added already" : nil, device.isOnline ? nil : "Offline", device.system] as [String?]).compactMap(\.self).joined(separator: " · ")).foregroundStyle(.secondary)
                        }
                        .font(.callout)
                    }
                    .toggleStyle(.checkbox)
                    .disabled(isThere)
                }
                .frame(height: 220)
                .overlay {
                    if devices == nil, problem == nil { ProgressView().controlSize(.small) } else if devices?.isEmpty == true { Text("No other computers in your network").foregroundStyle(.secondary) }
                }
                Form {
                    TextField("User", text: $user, prompt: Text(NSUserName()))
                    Picker("Group", selection: $group) {
                        Text("Ungrouped").tag(String?.none)
                        ForEach(model.groupChoices, id: \.id) { Text($0.title).tag(String?.some($0.id)) }
                    }
                }
                Text("Tailscale doesn’t say whether a computer takes ssh, or for which user. The new hosts are ordinary ones, so you can change them later.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let problem { Label(problem, systemImage: "exclamationmark.triangle").font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel") { model.sheet = nil }.keyboardShortcut(.cancelAction)
                Button(chosen.count > 1 ? "Add \(chosen.count) Hosts" : "Add", action: add).keyboardShortcut(.defaultAction).disabled(chosen.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
        .task {
            group = model.currentSpace?.groupID
            guard let tailscale = Tailscale.find() else { isInstalled = false; return }
            do { devices = try await tailscale.devices() } catch { problem = (error as? Tailscale.Failure)?.message ?? model.explain(error) }
        }
    }

    private func isThere(_ device: Tailscale.Device) -> Bool { model.inventory?.hosts.contains { $0.address.lowercased() == device.address.lowercased() } ?? false }

    private func add() {
        let user = user.trimmingCharacters(in: .whitespaces)
        if model.addHosts((devices ?? []).filter { chosen.contains($0.id) }.map { ($0.name, [("HostName", $0.address)] + (user.isEmpty ? [] : [("User", user)])) }, group: group) { model.sheet = nil }
    }
}
