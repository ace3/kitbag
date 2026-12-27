import SSHRuntime
import SwiftUI

/// The Cloudflare tunnels that run on this Mac. Read-only.
struct TunnelsPage: View {
    let model: AppModel
    @ViewState private var tunnels: [Tunnel]?

    var body: some View {
        Group {
            if let tunnels, tunnels.isEmpty {
                ContentUnavailableView("No Tunnels on This Mac", systemImage: "cloud", description: Text("A cloudflared tunnel shows up here while it runs, or when a launch service starts it."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(tunnels ?? []) { TunnelCard(model: model, tunnel: $0) }
                        if tunnels != nil {
                            Text("SSH Editor only shows tunnels. Start, stop or change them with cloudflared or in Cloudflare’s dashboard.").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4)
                        }
                    }
                    .frame(maxWidth: 760)
                    .padding(20)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .task(id: model.refreshCount) {
            let home = model.home
            tunnels = await Task.detached { await TunnelList.find(home: home) }.value
        }
    }
}

private struct TunnelCard: View {
    let model: AppModel
    let tunnel: Tunnel

    /// Running without a connection to Cloudflare is as good as down.
    private var state: (symbol: String, color: Color, text: String) {
        switch (tunnel.processID, tunnel.connections) {
        case (nil, _): ("stop.circle", .secondary, "Not running")
        case (_, 0): ("exclamationmark.triangle.fill", .orange, "Running, but not connected to Cloudflare")
        case (_, let count?): ("checkmark.circle.fill", .green, count == 1 ? "1 connection to Cloudflare" : "\(count) connections to Cloudflare")
        case (_, nil): ("questionmark.circle", .secondary, "Running. It doesn’t say whether it is connected.")
        }
    }

    var body: some View {
        GlassGroup {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: state.symbol).font(.system(size: 16)).foregroundStyle(state.color).frame(width: 20).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(tunnel.name).font(.headline)
                    Text(state.text)
                    if tunnel.usesToken {
                        Text("It runs with a token, so its hostnames are in Cloudflare’s dashboard.").foregroundStyle(.secondary)
                    }
                    if tunnel.processID != nil, !tunnel.usesToken, tunnel.configPath == nil {
                        Text("None of your config files describes it. Another app may have started it.").foregroundStyle(.secondary)
                    }
                    ForEach(tunnel.routes, id: \.self) { Text("\($0.hostname) → \($0.service)") }
                    Text([tunnel.processID.map { "Process \($0)" }, tunnel.service.map { "Started by \($0)" } ?? (tunnel.processID == nil ? nil : "Not started by a launch service"), tunnel.configPath.map(model.short), tunnel.program.map(model.short)]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
        }
        .accessibilityElement(children: .combine)
    }
}
