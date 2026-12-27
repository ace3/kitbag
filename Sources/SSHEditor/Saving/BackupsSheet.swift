import SSHConfigKit
import SwiftUI

/// The copies made before each save. Restoring one makes unsaved edits, to be reviewed like any other.
struct BackupsSheet: View {
    let model: AppModel
    @ViewState private var backups: [Backup]?
    @ViewState private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Restore a Backup").font(.title3.weight(.semibold))
                Text("Each one is how your files were just before a save.").font(.callout).foregroundStyle(.secondary)
            }
            .padding(16)
            Divider()
            Group {
                if let failure {
                    ContentUnavailableView("Can’t Read the Backups", systemImage: "exclamationmark.triangle", description: Text(failure))
                } else if let backups, backups.isEmpty {
                    ContentUnavailableView("No Backups Yet", systemImage: "clock.arrow.circlepath", description: Text("SSH Editor makes one each time you save."))
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(backups ?? []) { backup in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(backup.date.formatted(date: .abbreviated, time: .standard))
                                        Text(backup.paths.map(model.short).joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button("Restore…") {
                                        model.sheet = nil
                                        Task {
                                            // The next sheet can only open once this one is gone.
                                            try? await Task.sleep(for: .milliseconds(400))
                                            await model.restore(backup)
                                        }
                                    }
                                    .glassButton()
                                }
                                .optionRow(isLast: backup.id == backups?.last?.id)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Spacer()
                Button("Close") { model.sheet = nil }.keyboardShortcut(.cancelAction)
            }
            .padding(16)
        }
        .frame(width: 520, height: 420)
        .task {
            do { backups = try await model.backups() } catch { failure = model.explain(error) }
        }
    }
}
