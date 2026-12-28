import SSHConfigKit
import SSHRuntime
import SwiftUI

/// Tries the host and everything on the way to it, with one group of results per host.
struct HostTest: View {
    let model: AppModel
    let host: HostEntry

    var body: some View {
        let run = model.tests[host.alias]
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    if run?.isRunning == true {
                        Button("Stop") { model.stopTest(host) }.glassButton()
                        ProgressView().controlSize(.small)
                    } else {
                        Button(run == nil ? "Test Connection" : "Test Again") { model.test(host) }.glassButton(prominent: true)
                        if let run { Text(run.date.formatted(date: .omitted, time: .shortened)).font(.callout).foregroundStyle(.secondary) }
                    }
                }
                Text(model.hasChanges ? "Tests the saved version, without your unsaved changes." : "Signs in to each host on the way and leaves again. It never accepts a new host key.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(run?.hops ?? []) { hop in
                OptionGroup(title: hop.duration.map { "\(hop.name) · \($0.formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1))))" } ?? hop.name) {
                    if hop.steps.isEmpty { Text("Trying…").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).optionRow(isLast: true) }
                    ForEach(hop.steps) { step in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Image(systemName: step.outcome.symbol).foregroundStyle(step.outcome.color).frame(width: 16).accessibilityLabel(step.outcome.title)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(step.title)
                                Text(step.detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                            Spacer(minLength: 0)
                        }
                        .optionRow(isLast: step == hop.steps.last && hop.signIn == nil)
                    }
                    if let hostname = hop.signIn {
                        HStack(spacing: 10) {
                            Button("Sign In…") { model.signIn(to: hostname, then: host) }.glassButton().disabled(model.isSigningIn)
                            Text(model.isSigningIn ? "Finish in your browser." : "Opens your browser.").font(.caption).foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        }
                        .optionRow(isLast: true)
                    }
                }
            }
            SavedHostKeys(model: model, host: host)
        }
    }
}

/// What known_hosts has for a host, so a missing key is seen before connecting.
private struct SavedHostKeys: View {
    let model: AppModel
    let host: HostEntry
    @ViewState private var entries: [KnownHostsFile.Entry]?

    var body: some View {
        let place = model.hostKeyPlace(of: host)
        OptionGroup(title: "Saved host keys") {
            if let entries, entries.isEmpty {
                Text("None for “\(place.name)”. Connect once in the terminal and check the fingerprint.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).optionRow(isLast: true)
            }
            ForEach(entries ?? []) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    Text(KnownHostsFile.title(ofKeyType: entry.keyType))
                    Text(entry.fingerprint).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .optionRow(isLast: entry == entries?.last)
            }
        }
        .task(id: [place.name] + place.files + ["\(model.tests[host.alias]?.isRunning == true)"]) {
            entries = await Task.detached {
                place.files.flatMap { path in ((try? KnownHostsFile(path: path)) ?? nil)?.entries.filter { $0.matches(place.name) } ?? [] }
            }.value
        }
    }
}

extension KnownHostsFile {
    static func title(ofKeyType type: String) -> String {
        switch type {
        case "ssh-ed25519": "ED25519"
        case "ssh-rsa": "RSA"
        case let type where type.hasPrefix("ecdsa-sha2-"): "ECDSA"
        default: type
        }
    }
}

extension ConnectionTest.Outcome {
    var symbol: String {
        switch self {
        case .passed: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .failed: "xmark.octagon.fill"
        case .skipped: "minus.circle"
        }
    }

    var color: Color {
        switch self {
        case .passed: .green
        case .warning: .orange
        case .failed: .red
        case .skipped: .secondary
        }
    }

    var title: String {
        switch self {
        case .passed: "Passed"
        case .warning: "Warning"
        case .failed: "Failed"
        case .skipped: "Skipped"
        }
    }
}
