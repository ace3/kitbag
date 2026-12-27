import SSHConfigKit
import SwiftUI

/// Earlier versions of one host, from the backups made at each save.
struct HostHistory: View {
    let model: AppModel
    let host: HostEntry
    @ViewState private var versions: [HostVersion]?
    @ViewState private var failure: String?

    var body: some View {
        let current = model.draft?.text(of: host) ?? ""
        VStack(alignment: .leading, spacing: 18) {
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle").font(.callout)
            } else if let versions, versions.isEmpty {
                Text("This host has no earlier versions. SSH Editor keeps one each time you save a change to it.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(versions ?? []) { version in
                OptionGroup(title: "Until \(version.date.formatted(date: .abbreviated, time: .shortened))") {
                    if let text = version.text {
                        Text(text.trimmingCharacters(in: .newlines))
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                        Divider().padding(.leading, 12)
                        HStack {
                            Spacer()
                            if text.trimmingCharacters(in: .newlines) == current.trimmingCharacters(in: .newlines) {
                                Text("Same as now").foregroundStyle(.secondary)
                            } else {
                                Button("Use This Version") { model.edit("Restore Host", host) { try $0.setText(text, of: $1) } }
                                    .buttonStyle(.link)
                                    .disabled(!model.canEdit(host))
                            }
                        }
                        .optionRow(isLast: true)
                    } else {
                        Text("The host didn’t exist, or had another name.").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).optionRow(isLast: true)
                    }
                }
            }
        }
        .task(id: [host.id, model.savedText(of: host) ?? ""]) {
            do {
                versions = try await model.history(of: host)
                failure = nil
            } catch { failure = model.explain(error) }
        }
    }
}
