import SSHRuntime
import SwiftUI

/// One command on several hosts.
@Observable
final class RunsModel {
    enum Outcome: Equatable {
        case waiting
        case running
        /// The command's own code.
        case ended(Int32, output: String, errors: String, isCut: Bool)
        /// It didn't get there.
        case failed(String)
        case stopped

        var isOver: Bool { self != .waiting && self != .running }
        var isGood: Bool { if case .ended(0, _, _, _) = self { true } else { false } }
    }

    /// Hosts with the same answer.
    struct Answer: Identifiable {
        let outcome: Outcome
        var hosts: [String]
        var id: String { hosts[0] }
    }

    var command = ""
    var chosen: Set<String> = []
    /// What waits for the user's yes.
    var question: Question?
    struct Question: Identifiable { let id = UUID(); let command: String, hosts: [String] }

    /// Of the last run.
    private(set) var lastCommand = ""
    private(set) var hosts: [String] = []
    private(set) var outcomes: [String: Outcome] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    private(set) var isRunning = false

    /// Gets every key approved first, and finds which jump host each one uses.
    @ObservationIgnored var prepare: ([String]) async -> [String: Result<Way, Error>] = { _ in [:] }
    struct Way { let jump: String?; let run: (String) async throws -> CommandResult }

    var answers: [Answer] {
        var all: [Answer] = []
        for host in hosts {
            let outcome = outcomes[host] ?? .waiting
            if let index = all.firstIndex(where: { $0.outcome == outcome }) { all[index].hosts.append(host) } else { all.append(Answer(outcome: outcome, hosts: [host])) }
        }
        // What went wrong first, and what isn't over last.
        func rank(_ outcome: Outcome) -> Int { outcome.isGood ? 1 : outcome.isOver ? 0 : 2 }
        return all.enumerated().sorted { (rank($0.element.outcome), $0.offset) < (rank($1.element.outcome), $1.offset) }.map(\.element)
    }

    /// Only after the user saw the command and the hosts and said yes.
    func run(_ question: Question) {
        guard !isRunning else { return }
        (lastCommand, hosts, outcomes, isRunning) = (question.command, question.hosts, Dictionary(uniqueKeysWithValues: question.hosts.map { ($0, .waiting) }), true)
        task = Task {
            let ways = await prepare(question.hosts)
            // A few at once, and fewer through the same jump host, which would turn some away.
            let all = Gate(5)
            var jumps: [String: Gate] = [:]
            for case .success(let way) in ways.values { if let jump = way.jump, jumps[jump] == nil { jumps[jump] = Gate(2) } }
            let parts = question.hosts.map { host in
                Task {
                    let jump = Self.jump(ways[host]).flatMap { jumps[$0] }, first = await jump?.enter(), second = await all.enter()
                    defer { second.leave(); first?.leave() }
                    if Task.isCancelled { return }
                    outcomes[host] = .running
                    outcomes[host] = await outcome(ways[host], question.command)
                }
            }
            await withTaskCancellationHandler { for part in parts { await part.value } } onCancel: { parts.forEach { $0.cancel() } }
            for host in hosts where outcomes[host]?.isOver != true { outcomes[host] = .stopped }
            isRunning = false
        }
    }

    private static func jump(_ way: Result<Way, Error>?) -> String? { if case .success(let way)? = way { way.jump } else { nil } }

    private func outcome(_ way: Result<Way, Error>?, _ command: String) async -> Outcome {
        do {
            guard let result = try await way?.get().run(command) else { return .stopped }
            if Task.isCancelled { return .stopped }
            // ssh's own code. A command may end with it too.
            if result.status == 255, !result.errorOutput.isEmpty { return .failed(ServerFailure.reason(result.errorOutput)) }
            return .ended(result.status, output: result.output.trimmingCharacters(in: .newlines), errors: result.errorOutput.trimmingCharacters(in: .newlines), isCut: result.isCut)
        } catch { return Task.isCancelled ? .stopped : .failed(error.localizedDescription) }
    }

    func stop() { task?.cancel() }

    #if DEBUG
    var summary: String { "\(isRunning ? "running " : "")" + answers.map { "\($0.hosts): \($0.outcome)" }.joined(separator: " | ").replacing("\n", with: "⏎") }
    #endif
}
