import AppKit
import SSHRuntime
import SwiftUI

/// Looks at the servers the user picked, while the Overview page is in sight.
@Observable
final class ServersModel {
    enum Tab { case servers, run }
    enum Part { case state, containers }

    /// A change to a container that waits for the user's yes.
    struct Question: Identifiable {
        let id = UUID()
        let alias: String, container: Container, change: ContainerList.Change
    }

    /// What is known about one server's containers.
    enum Containers: Equatable {
        case none
        case list(ContainerList)
        case problem(String)
    }

    var tab = Tab.servers { didSet { if tab != oldValue { look() } } }
    /// The server that is shown alone.
    var selected: String? { didSet { if selected != oldValue { hurry(selected) } } }
    var part = Part.state { didSet { if part != oldValue { hurry(selected) } } }
    var isChoosing = false
    var question: Question?

    private(set) var watched: [String] { didSet { defaults.set(watched, forKey: SettingKey.watchedServers) } }
    private(set) var links: [String: ServerLink] = [:]
    /// The last answer of each. It stays while a lost connection comes back.
    private(set) var states: [String: ServerState] = [:]
    private(set) var containers: [String: Containers] = [:]
    /// Containers that are being started or stopped.
    private(set) var changing: Set<String> = []

    @ObservationIgnored private let defaults: UserDefaults
    /// Connects to a host. The flag says whether the user is there to answer.
    @ObservationIgnored var connect: (String, Bool) async throws -> ServerConnection = { _, _ in throw CancellationError() }
    @ObservationIgnored var show: (Notice) -> Void = { _ in }
    @ObservationIgnored private var connections: [String: ServerConnection] = [:]
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var naps: [String: Task<Void, Never>] = [:]
    /// Many servers can be behind one jump host, which turns away too many at once.
    @ObservationIgnored private let gate = Gate(4)
    @ObservationIgnored private var isOnPage = false

    init(defaults: UserDefaults) {
        self.defaults = defaults
        watched = defaults.stringArray(forKey: SettingKey.watchedServers) ?? []
        // Another window went away from over it.
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
    }

    // MARK: Which ones

    func isWatched(_ alias: String) -> Bool { watched.contains(alias) }

    func watch(_ alias: String, _ isOn: Bool = true) {
        if isOn {
            if !watched.contains(alias) { watched.append(alias) }
            if isInSight { open(alias, byUser: true) }
        } else {
            watched.removeAll { $0 == alias }
            if selected == alias { selected = nil }
            close(alias)
        }
    }

    // MARK: Looking

    private var isInSight: Bool {
        #if DEBUG
        // A test's window is behind the others.
        if ProcessInfo.processInfo.environment["KITBAG_SNAPSHOT"] != nil { return isOnPage && tab == .servers }
        #endif
        return isOnPage && tab == .servers && NSApp.occlusionState.contains(.visible)
    }

    func appeared() { isOnPage = true; look() }
    func disappeared() { isOnPage = false }

    /// Connects to those that aren't yet, and lets the others look again.
    private func look() {
        guard isInSight else { return }
        for alias in watched {
            if tasks[alias] != nil { naps[alias]?.cancel() } else if links[alias]?.needsUser != true { open(alias, byUser: false) }
        }
    }

    /// Those that waited for a key in the vault.
    func vaultOpened() { for (alias, link) in links where link == .needsVault { if isInSight { open(alias, byUser: false) } else { links[alias] = nil } } }

    func refresh() { for alias in selected.map({ [$0] }) ?? watched { if tasks[alias] == nil { open(alias, byUser: true) } else { hurry(alias) } } }

    private func hurry(_ alias: String?) { if let alias { naps[alias]?.cancel() } }

    func open(_ alias: String, byUser: Bool) {
        guard tasks[alias] == nil else { return hurry(alias) }
        tasks[alias] = Task { await keepLooking(alias, byUser: byUser) }
    }

    private func close(_ alias: String) {
        tasks.removeValue(forKey: alias)?.cancel()
        naps.removeValue(forKey: alias)?.cancel()
        (links[alias], states[alias], containers[alias]) = (nil, nil, nil)
        if let connection = connections.removeValue(forKey: alias) { Task { await connection.close() } }
    }

    /// Connects, asks again and again, and leaves once the page was out of sight for some time.
    private func keepLooking(_ alias: String, byUser: Bool) async {
        var retries = Retries(), isUserThere = byUser, lastSeen = ContinuousClock.now
        while !Task.isCancelled {
            if isInSight { lastSeen = .now } else if ContinuousClock.now - lastSeen > .seconds(120) { return leave(alias) } else {
                await nap(alias, .seconds(15))
                continue
            }
            do {
                if connections[alias] == nil {
                    if links[alias]?.needsUser != false || links[alias] == nil { links[alias] = .connecting }
                    let place = await gate.enter()
                    defer { place.leave() }
                    if Task.isCancelled { return }
                    let connection = try await connect(alias, isUserThere)
                    if Task.isCancelled { return await connection.close() }
                    connections[alias] = connection
                    isUserThere = false
                }
                guard let connection = connections[alias] else { continue }
                let state = try await ServerState.of(connection, withPrograms: selected == alias && part == .state)
                if Task.isCancelled { return }
                (states[alias], links[alias]) = (state, .open)
                retries = Retries()
                if selected == alias, part == .containers { await readContainers(alias, connection) }
                await nap(alias, .seconds(selected == alias ? 4 : 15))
            } catch {
                if Task.isCancelled { return }
                if let connection = connections.removeValue(forKey: alias) { Task { await connection.close() } }
                if let pause = error as? ServerLink.Pause { return stop(alias, pause.state) }
                let failure = error as? ServerFailure
                guard failure?.isTemporary == true else { return stop(alias, .failed(failure?.message ?? error.localizedDescription)) }
                links[alias] = .waiting(failure!.message)
                if await nap(alias, retries.next()) { retries = Retries() }
            }
        }
    }

    private func readContainers(_ alias: String, _ connection: ServerConnection) async {
        let found: Containers
        do { found = try await ContainerList.on(connection).map { .list($0) } ?? .none } catch { found = .problem(error.localizedDescription) }
        if connections[alias] === connection { containers[alias] = found }
    }

    /// Whether it was cut short.
    @discardableResult
    private func nap(_ alias: String, _ time: Duration) async -> Bool {
        let nap = Task { () -> Void in try? await Task.sleep(for: time) }
        naps[alias] = nap
        await nap.value
        if naps[alias] == nap { naps[alias] = nil }
        return nap.isCancelled
    }

    private func stop(_ alias: String, _ link: ServerLink) {
        tasks[alias] = nil
        links[alias] = link
    }

    private func leave(_ alias: String) {
        tasks[alias] = nil
        links[alias] = nil
        if let connection = connections.removeValue(forKey: alias) { Task { await connection.close() } }
    }

    /// Without waiting for it.
    func quit() {
        tasks.values.forEach { $0.cancel() }
        connections.values.forEach { $0.stop() }
    }

    // MARK: Containers

    /// Only after the user said yes.
    func perform(_ question: Question) {
        let failure = "Can’t \(question.change.title) “\(question.container.name)”"
        guard let connection = connections[question.alias] else { return show(Notice(title: failure, message: "The connection to “\(question.alias)” is gone. Try again once it is back.")) }
        guard case .list(let list)? = containers[question.alias], changing.insert(question.container.id).inserted else { return }
        Task {
            do { try await list.change(question.container, question.change, on: connection) } catch {
                show(Notice(title: failure, message: error.localizedDescription))
            }
            await readContainers(question.alias, connection)
            changing.remove(question.container.id)
        }
    }

    #if DEBUG
    var summary: String {
        watched.map { alias in
            let state = states[alias], list = switch containers[alias] { case .list(let list)?: "\(list.containers.map { "\($0.name) \($0.phase)" })"; case .problem(let text)?: text; case Containers.none?: "none"; case nil: "-" }
            return "\(alias) \(links[alias].map { "\($0)" } ?? "off") \(state?.system ?? "-") disks:\(state?.disks.count ?? 0) programs:\(state?.programs.count ?? 0) \(state?.concerns ?? []) containers:\(list)"
        }.joined(separator: " | ") + " selected:\(selected ?? "-")"
    }
    #endif
}

extension ContainerList.Change {
    var title: String { switch self { case .start: "Start"; case .stop: "Stop"; case .restart: "Restart" } }
}

/// Lets only some in at the same time.
final class Gate {
    struct Place { fileprivate let gate: Gate; func leave() { gate.leave() } }

    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []
    init(_ count: Int) { free = count }

    func enter() async -> Place {
        if free > 0 { free -= 1 } else { await withCheckedContinuation { waiting.append($0) } }
        return Place(gate: self)
    }

    private func leave() { if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() } }
}
