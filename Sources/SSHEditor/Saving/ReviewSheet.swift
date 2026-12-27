import SSHConfigKit
import SwiftUI

/// What saving would do, worked out with ssh before anything is written.
struct ReviewSheet: View {
    let model: AppModel
    @ViewState private var plan: SavePlan?
    @ViewState private var failure: String?
    @ViewState private var commands: [String] = []
    @ViewState private var acceptsSideEffects = false
    @ViewState private var isSaving = false
    @ViewState private var attempt = 0

    var body: some View {
        let sideEffects = plan.map(model.sideEffects) ?? []
        VStack(alignment: .leading, spacing: 0) {
            Text("Review Changes").font(.title3.weight(.semibold)).padding(16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if model.isOldAppRunning {
                        Notes("SSH Config Editor is open. Quit it without saving, or it may write its older copy over these changes.", "exclamationmark.triangle.fill", .orange)
                    }
                    if !commands.isEmpty {
                        Text("Your config runs a command to decide some settings. To check your changes, ssh has to run it too:")
                        Code(commands.joined(separator: "\n\n"))
                        Button(commands.count == 1 ? "Allow This Command" : "Allow These Commands") {
                            model.approve(commands)
                            attempt += 1
                        }
                        .glassButton()
                    } else if let failure {
                        Notes(failure, "xmark.octagon.fill", .red)
                    } else if let plan {
                        summary(plan, sideEffects)
                        ForEach(plan.diffs, id: \.path) { DiffView(diff: $0, path: model.short($0.path)) }
                    } else {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Asking ssh what changes").foregroundStyle(.secondary)
                        }
                    }
                }
                .font(.callout)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack(spacing: 10) {
                if !sideEffects.isEmpty, plan?.rejection == nil {
                    Toggle(sideEffects.count == 1 ? "I expect this for the host I didn’t edit" : "I expect this for the \(sideEffects.count) hosts I didn’t edit", isOn: $acceptsSideEffects)
                }
                Spacer()
                Button("Cancel") { model.sheet = nil }.keyboardShortcut(.cancelAction).disabled(isSaving)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(plan == nil || plan?.rejection != nil || isSaving || (!sideEffects.isEmpty && !acceptsSideEffects))
            }
            .padding(16)
        }
        .frame(width: 640, height: 560)
        .interactiveDismissDisabled(isSaving)
        .task(id: attempt) {
            plan = nil
            failure = nil
            commands = []
            do {
                plan = try await model.plan()
            } catch ConfigSaveError.unapprovedCommands(let found) {
                commands = found
            } catch {
                failure = model.explain(error)
            }
        }
    }

    @ViewBuilder
    private func summary(_ plan: SavePlan, _ sideEffects: [String]) -> some View {
        let edited = plan.affectedHosts.subtracting(sideEffects).sorted()
        if let rejection = plan.rejection {
            Notes("ssh rejects this version, so it can’t be saved: \(rejection)\(plan.wasAlreadyRejected ? "\nIt rejects the current file too." : "")", "xmark.octagon.fill", .red)
        } else {
            if plan.affectedHosts.isEmpty {
                Notes("No host changes how it connects.", "checkmark.circle.fill", .green)
            } else {
                if !edited.isEmpty { Notes(describe(edited, plan) + (sideEffects.isEmpty ? " No other host is affected." : ""), "checkmark.circle.fill", .green) }
                if !sideEffects.isEmpty { Notes("Hosts you didn’t edit are affected too. " + describe(sideEffects, plan), "exclamationmark.triangle.fill", .orange) }
            }
            if !plan.effects.isEmpty {
                DisclosureGroup("What ssh will use differently") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(plan.effects, id: \.alias) { effect in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(effect.alias).fontWeight(.medium)
                                ForEach(effect.changes, id: \.option) { change in
                                    Text("\(change.option): \(list(change.before)) → \(list(change.after))").foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                }
            }
        }
    }

    /// "Adds 1 host: a. Changes 2 hosts: b, c."
    private func describe(_ names: [String], _ plan: SavePlan) -> String {
        let added = names.filter(plan.addedAliases.contains), removed = names.filter(plan.removedAliases.contains)
        let changed = names.filter { !added.contains($0) && !removed.contains($0) }
        return [("Adds", added), ("Changes", changed), ("Removes", removed)].filter { !$0.1.isEmpty }
            .map { "\($0.0) \($0.1.count) \($0.1.count == 1 ? "host" : "hosts"): \($0.1.joined(separator: ", "))." }.joined(separator: " ")
    }

    private func list(_ values: [String]) -> String { values.isEmpty ? "not set" : values.joined(separator: ", ") }

    private func save() {
        guard let plan else { return }
        isSaving = true
        Task {
            do {
                try await model.save(plan)
                model.sheet = nil
            } catch {
                self.plan = nil
                failure = model.explain(error)
                await model.reload()
            }
            isSaving = false
        }
    }
}

private struct Notes: View {
    let text: String, symbol: String, color: Color

    init(_ text: String, _ symbol: String, _ color: Color) { self.text = text; self.symbol = symbol; self.color = color }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
            Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct Code: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        GlassGroup { Text(text).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).padding(12) }
    }
}

/// The changed lines of one file, with their numbers. Removed lines carry the old number.
struct DiffView: View {
    let diff: FileDiff
    let path: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(path).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 4)
            GlassGroup {
                ScrollView(.horizontal) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(diff.lines.enumerated()), id: \.offset) { index, line in
                            // Whose line it is, unless the line itself says so.
                            if let section = line.section, index == 0 || diff.lines[index - 1].section != section, section != line.text.trimmingCharacters(in: .whitespaces) {
                                Text(section).foregroundStyle(.secondary).padding(.leading, 62).padding(.vertical, 3)
                            }
                            let isAdded = line.kind == .added
                            HStack(spacing: 8) {
                                Text("\(line.number)").foregroundStyle(.tertiary).frame(width: 36, alignment: .trailing)
                                Text(isAdded ? "+" : "−").foregroundStyle(isAdded ? .green : .red)
                                Text(line.text.isEmpty ? " " : line.text.replacingOccurrences(of: "\t", with: "    "))
                                    .fixedSize()
                            }
                            .padding(.trailing, 12)
                            .padding(.vertical, 1)
                            .frame(minWidth: 608, alignment: .leading)
                            .background((isAdded ? Color.green : .red).opacity(0.12))
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(isAdded ? "Added" : "Removed") line \(line.number): \(line.text)")
                        }
                    }
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(.vertical, 8)
                }
            }
        }
    }
}
