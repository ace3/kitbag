import SSHConfigKit
import SSHRuntime
import SwiftUI

/// Known problems in the SSH setup, each with what to do about it. A fix is an unsaved edit like any other.
struct DoctorPage: View {
    let model: AppModel

    var body: some View {
        let findings = model.findings
        Group {
            if findings.isEmpty, !model.isCheckingCloudflare {
                ContentUnavailableView("Nothing to Fix", systemImage: "checkmark.circle", description: Text("Your SSH setup has none of the problems this app looks for."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(findings) { FindingCard(model: model, finding: $0) }
                    }
                    .frame(maxWidth: 760)
                    .padding(20)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .task { await model.checkCloudflare() }
    }
}

struct CheckAgainButton: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            if model.isCheckingCloudflare {
                ProgressView().controlSize(.small)
                Text("Asking Cloudflare").font(.callout).foregroundStyle(.secondary)
            }
            Button("Check Again") {
                Task {
                    await model.reload()
                    await model.checkCloudflare(again: true)
                }
            }
            .glassButton()
            .disabled(model.isCheckingCloudflare)
        }
    }
}

private struct FindingCard: View {
    let model: AppModel
    let finding: Finding

    var body: some View {
        GlassGroup {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: finding.severity.symbol)
                    .font(.system(size: 16))
                    .foregroundStyle(finding.severity.color)
                    .frame(width: 20)
                    .accessibilityLabel(finding.severity.title)
                VStack(alignment: .leading, spacing: 6) {
                    Text(finding.title).font(.headline)
                    Text(finding.detail)
                    Text(finding.advice).foregroundStyle(.secondary)
                    let hosts = finding.hosts.compactMap(model.host(named:))
                    if !hosts.isEmpty || finding.file != nil || finding.fix != nil {
                        HStack(spacing: 12) {
                            if let fix = finding.fix, finding.file.map({ model.draft?.isManaged($0) != true }) ?? true {
                                Button(fix.title) { model.apply(fix) }.glassButton().help("Makes the change without saving it yet")
                            }
                            if hosts.count == 1 {
                                Button("Show \(hosts[0].alias)") { model.show(hosts[0]) }.buttonStyle(.link)
                            } else if !hosts.isEmpty {
                                Menu("Show host (\(hosts.count))") {
                                    ForEach(hosts) { host in Button(host.alias) { model.show(host) } }
                                }
                                .menuStyle(.button)
                                .buttonStyle(.link)
                                .fixedSize()
                            }
                            if let file = finding.file {
                                Button("Show \(model.short(file)) in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file)]) }
                                    .buttonStyle(.link)
                            }
                        }
                        .padding(.top, 2)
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

extension Finding.Fix {
    var title: String {
        switch self {
        case .liftInclude: "Move to Top"
        case .addInclude: "Add the Include"
        case .removeLine: "Remove This Line"
        case .acceptNewKeys: "Use accept-new"
        }
    }
}

extension Finding.Severity {
    var symbol: String {
        switch self {
        case .problem: "xmark.octagon.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .note: "info.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .problem: .red
        case .warning: .orange
        case .note: .secondary
        }
    }

    var title: String {
        switch self {
        case .problem: "Problem"
        case .warning: "Warning"
        case .note: "Note"
        }
    }
}
