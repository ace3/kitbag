import SwiftUI

/// Runs one command on the chosen hosts, after a last look at both.
struct RunPage: View {
    let model: AppModel
    @Bindable var runs: RunsModel

    var body: some View {
        // Those that are still there, in the order of the list.
        let hosts = model.hostSections(matching: "").flatMap(\.hosts).filter(runs.chosen.contains), command = runs.command.trimmingCharacters(in: .whitespacesAndNewlines)
        HStack(alignment: .top, spacing: 0) {
            HostChooser(model: model, isOn: runs.chosen.contains) { if $1 { runs.chosen.insert($0) } else { runs.chosen.remove($0) } }
                .padding(.leading, 20)
                .padding(.vertical, 14)
                .frame(width: 230)
            Divider().padding(.leading, 10)
            VStack(alignment: .leading, spacing: 12) {
                TextField("Command", text: $runs.command, prompt: Text("uptime"), axis: .vertical).font(.body.monospaced()).lineLimit(1...8).textFieldStyle(.roundedBorder).autocorrectionDisabled()
                HStack {
                    if runs.isRunning {
                        ProgressView().controlSize(.small)
                        Text("\(runs.outcomes.values.count(where: \.isOver)) of \(runs.hosts.count) done").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if runs.isRunning { Button("Stop") { runs.stop() }.glassButton() } else {
                        if hosts.count > 1 { Button("Try on One First…") { runs.question = .init(command: command, hosts: [hosts[0]]) }.glassButton().help("Only on \(hosts[0])") }
                        Button(hosts.count == 1 ? "Run on 1 Host…" : "Run on \(hosts.count) Hosts…") { runs.question = .init(command: command, hosts: hosts) }.glassButton(prominent: true).disabled(hosts.isEmpty)
                    }
                }
                .disabled(command.isEmpty && !runs.isRunning)
                if runs.hosts.isEmpty {
                    ContentUnavailableView("One Command, Several Hosts", systemImage: "square.stack.3d.up", description: Text("Choose hosts on the left and type a command. Kitbag shows you both once more before it runs. The command can’t ask questions back.")).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            Text(runs.lastCommand).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(3)
                            ForEach(runs.answers) { AnswerView(answer: $0) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(20)
        }
        .frame(maxHeight: .infinity)
        .padding(.top, 16)
        .sheet(item: $runs.question) { RunSheet(runs: runs, question: $0) }
    }
}

private struct RunSheet: View {
    let runs: RunsModel
    let question: RunsModel.Question

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(question.hosts.count == 1 ? "Run This on “\(question.hosts[0])”?" : "Run This on \(question.hosts.count) Hosts?").font(.title3.weight(.semibold))
            ScrollView { Text(question.command).font(.callout.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(10) }
                .frame(maxHeight: 140)
                .fixedSize(horizontal: false, vertical: true)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            if question.hosts.count > 1 { ScrollView { Text(question.hosts.joined(separator: "\n")).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 160).fixedSize(horizontal: false, vertical: true) }
            Text("Kitbag can’t undo what it does there.").font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { runs.question = nil }.keyboardShortcut(.cancelAction)
                // Not the default button, so that a stray Return runs nothing.
                Button("Run") { runs.question = nil; runs.run(question) }
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

/// One answer, and every host that gave it.
private struct AnswerView: View {
    let answer: RunsModel.Answer

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                symbol
                Text(answer.hosts.joined(separator: ", ")).fontWeight(.medium).textSelection(.enabled)
                if answer.hosts.count > 1 { Text("\(answer.hosts.count) hosts").foregroundStyle(.secondary) }
                Spacer(minLength: 8)
                Text(status).foregroundStyle(.secondary)
            }
            .font(.callout)
            if case .ended(_, let output, let errors, let isCut) = answer.outcome, !output.isEmpty || !errors.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    if !output.isEmpty { Text(output) }
                    if !errors.isEmpty { Text(errors).foregroundStyle(.orange) }
                    if isCut { Text("There was more. Kitbag keeps the first part.").font(.caption).foregroundStyle(.secondary) }
                }
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    @ViewBuilder private var symbol: some View {
        switch answer.outcome {
        case .waiting: Image(systemName: "clock").foregroundStyle(.secondary)
        case .running: ProgressView().controlSize(.mini)
        case .ended(0, _, _, _): Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .ended, .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .stopped: Image(systemName: "stop.circle").foregroundStyle(.secondary)
        }
    }

    private var status: String {
        switch answer.outcome {
        case .waiting: "Waiting"
        case .running: "Running"
        case .ended(0, let output, let errors, _): output.isEmpty && errors.isEmpty ? "Done, without a word" : "Done"
        case .ended(let code, _, _, _): "Ended with code \(code)"
        case .failed(let reason): reason
        case .stopped: "Stopped. It may still run on the server."
        }
    }
}
