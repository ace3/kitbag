import AppKit
import Network
import SSHRuntime
import SwiftUI

/// A port forward through one host.
struct HostForward: Hashable, Codable, Identifiable {
    let alias: String
    let forward: PortForward
    var id: Self { self }
}

/// Keeps tunnels open: one connection for each host, with the ports the user turned on.
@Observable
final class TunnelsModel {
    enum State: Equatable {
        case connecting
        case open
        /// It was lost and is tried again by itself.
        case waiting(String)
        case needsSignIn(CloudflareSignIn)
        /// A key that asks before each use, by name.
        case needsApproval(String)
        case needsVault
        case failed(String)

        /// Only the user can go on.
        var needsUser: Bool { switch self { case .connecting, .open, .waiting: false; default: true } }
    }

    /// Why a port isn't open although its connection is.
    struct Problem: Equatable {
        let text: String
        /// One that is free.
        var otherPort: Int?
    }

    /// What `connect` throws when it takes the user to go on.
    struct Pause: Error { let state: State }

    enum Tab { case forwards, ports, cloudflare }
    var tab = Tab.forwards
    var draft: TunnelDraft?

    /// From the saved config.
    private(set) var configured: [HostForward] = []
    /// Made on the Tunnels page. Gone when the app quits, unless they are in `starting`.
    private(set) var added: [HostForward] = []
    /// Opened again when the app starts.
    private(set) var starting: [HostForward] = []
    /// Turned on by the user, whether or not they are open now.
    private(set) var wanted: Set<HostForward> = [] { didSet { if wanted.isEmpty != oldValue.isEmpty { defaults.set(!wanted.isEmpty, forKey: SettingKey.hasTunnels) } } }
    /// By host.
    private(set) var states: [String: State] = [:]
    private(set) var opened: Set<HostForward> = []
    private(set) var problems: [HostForward: Problem] = [:]
    /// The last time the server couldn't reach where a port leads, by host.
    private(set) var troubles: [String: String] = [:]

    /// The host whose ports are shown; `nil` is this Mac.
    private(set) var portsHost: String?
    private(set) var ports: [ListeningPort]?
    private(set) var portsProblem: String?
    @ObservationIgnored private var portsTask: Task<Void, Never>?

    @ObservationIgnored private let defaults: UserDefaults
    /// Connects to a host. The flag says whether the user is there to answer.
    @ObservationIgnored var connect: (String, Bool, @escaping @Sendable (String) -> Void) async throws -> ForwardConnection = { _, _, _ in throw CancellationError() }
    @ObservationIgnored var listPorts: (String) async throws -> [ListeningPort] = { _ in [] }
    @ObservationIgnored private var connections: [String: ForwardConnection] = [:]
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    /// Pauses before a new try, which a change of the network ends.
    @ObservationIgnored private var naps: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var matching: Set<String> = []
    @ObservationIgnored private var mustMatchAgain: Set<String> = []
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var network: NWPathMonitor?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        // It may be left from a crash.
        defaults.set(false, forKey: SettingKey.hasTunnels)
        if let data = defaults.data(forKey: SettingKey.startingTunnels), let saved = try? JSONDecoder().decode([HostForward].self, from: data) { starting = saved }
    }

    // MARK: What there is

    /// Every host with a tunnel, and its tunnels.
    var hosts: [(alias: String, forwards: [HostForward])] {
        var all = configured, seen = Set(configured)
        for item in starting + added where seen.insert(item).inserted { all.append(item) }
        // One that is still on after its line left the config.
        for item in wanted.sorted(by: { $0.forward.port < $1.forward.port }) where seen.insert(item).inserted { all.append(item) }
        var order: [String] = []
        for item in all where !order.contains(item.alias) { order.append(item.alias) }
        return order.map { alias in (alias, all.filter { $0.alias == alias }) }
    }

    /// On this Mac, also by tunnels that are off now.
    private var usedPorts: Set<Int> { Set(hosts.flatMap(\.forwards).filter { $0.forward.kind != .remote }.map(\.forward.port)) }

    func isConfigured(_ item: HostForward) -> Bool { configured.contains(item) }
    func isStarting(_ item: HostForward) -> Bool { starting.contains(item) }
    var openCount: Int { opened.count }
    var needsUser: Bool { states.values.contains(where: \.needsUser) || !problems.isEmpty }

    /// The config was read. The first time, the tunnels that start with the app are opened.
    func use(_ forwards: [HostForward]) {
        if forwards != configured { configured = forwards }
        guard !hasStarted else { return }
        hasStarted = true
        wanted.formUnion(starting)
        for alias in Set(starting.map(\.alias)) { open(alias, byUser: false) }
    }

    // MARK: Changing

    func setOn(_ isOn: Bool, _ item: HostForward) {
        problems[item] = nil
        if isOn {
            wanted.insert(item)
            open(item.alias, byUser: true)
        } else {
            // It stays on the page, to be turned on again.
            if !configured.contains(item), !starting.contains(item), !added.contains(item) { added.append(item) }
            wanted.remove(item)
            if wanted.contains(where: { $0.alias == item.alias }) { Task { await match(item.alias) } } else { close(item.alias) }
        }
    }

    func add(_ item: HostForward, startsWithApp: Bool = false) {
        if !configured.contains(item), !added.contains(item) { added.append(item) }
        if startsWithApp { setStarting(true, item) }
        setOn(true, item)
    }

    func setStarting(_ isStarting: Bool, _ item: HostForward) {
        if !isStarting, !configured.contains(item), !added.contains(item) { added.append(item) }
        starting.removeAll { $0 == item }
        if isStarting { starting.append(item) }
        defaults.set(try? JSONEncoder().encode(starting), forKey: SettingKey.startingTunnels)
    }

    /// Only for one that isn't in the config.
    func remove(_ item: HostForward) {
        setOn(false, item)
        setStarting(false, item)
        added.removeAll { $0 == item }
    }

    /// Opens the same way on another port of this Mac.
    func use(port: Int, for item: HostForward) {
        guard let forward = item.forward.with(port: port) else { return }
        let new = HostForward(alias: item.alias, forward: forward), wasStarting = starting.contains(item)
        if configured.contains(item) { setOn(false, item) } else { remove(item) }
        add(new, startsWithApp: wasStarting && !configured.contains(item))
    }

    /// The tunnel on this Mac that leads to a port of a server.
    func forward(to port: ListeningPort, of alias: String) -> HostForward? {
        hosts.first { $0.alias == alias }?.forwards.first { $0.forward.kind == .local && $0.forward.hostPort == port.port && ["localhost", "127.0.0.1", port.target].contains($0.forward.host) }
    }

    /// Opens a server's port on this Mac, on the same number if it is free.
    func bring(_ port: ListeningPort, of alias: String) {
        if let item = forward(to: port, of: alias) { return setOn(true, item) }
        Task {
            let mine = (try? await ListeningPorts.onThisMac()) ?? [], used = usedPorts
            guard let forward = PortForward(.local, port: mine.freePort(like: port.port, except: used), host: port.target, hostPort: port.port) else { return }
            add(HostForward(alias: alias, forward: forward))
        }
    }

    // MARK: Connections

    /// Tries again now, such as after a sign-in.
    func open(_ alias: String, byUser: Bool) {
        watchNetwork()
        if tasks[alias] == nil {
            tasks[alias] = Task { await keepOpen(alias, byUser: byUser) }
        } else if connections[alias] != nil {
            Task { await match(alias) }
        } else { naps[alias]?.cancel() }
    }

    private func close(_ alias: String) {
        let old = tasks.removeValue(forKey: alias)
        old?.cancel()
        naps.removeValue(forKey: alias)?.cancel()
        let connection = connections.removeValue(forKey: alias)
        forget(alias)
        // Its ports have to be free before the same ones are opened again.
        if let connection { closing[alias] = Task { await connection.close() } }
    }
    @ObservationIgnored private var closing: [String: Task<Void, Never>] = [:]

    private func forget(_ alias: String) {
        states[alias] = nil
        troubles[alias] = nil
        opened = opened.filter { $0.alias != alias }
        problems = problems.filter { $0.key.alias != alias }
    }

    /// Connects, and again whenever the connection is lost, until the last port of the host is turned off.
    private func keepOpen(_ alias: String, byUser: Bool) async {
        // A mistake in something new is better shown than tried again.
        var retries = Retries(), isUserThere = byUser, wasOpen = !byUser
        await closing.removeValue(forKey: alias)?.value
        while !Task.isCancelled {
            states[alias] = .connecting
            do {
                let connection = try await connect(alias, isUserThere) { [weak self] trouble in Task { @MainActor in if self?.connections[alias] != nil { self?.troubles[alias] = trouble } } }
                if Task.isCancelled { return await connection.close() }
                (isUserThere, wasOpen) = (false, true)
                connections[alias] = connection
                await match(alias)
                if Task.isCancelled { return }
                states[alias] = .open
                let start = ContinuousClock.now, reason = await connection.waitUntilEnded()
                if Task.isCancelled { return }
                connections[alias] = nil
                opened = opened.filter { $0.alias != alias }
                troubles[alias] = nil
                if ContinuousClock.now - start > .seconds(60) { retries = Retries() }
                states[alias] = .waiting(reason.message)
            } catch {
                if Task.isCancelled { return }
                if let pause = error as? Pause { return stop(alias, pause.state) }
                let failure = error as? ForwardFailure
                guard failure?.isTemporary == true, wasOpen else { return stop(alias, .failed(failure?.message ?? error.localizedDescription)) }
                states[alias] = .waiting(failure!.message)
            }
            let delay = retries.next(), nap = Task { () -> Void in try? await Task.sleep(for: delay) }
            naps[alias] = nap
            await nap.value
            if Task.isCancelled { return }
            naps[alias] = nil
            // Something changed, so the next tries may work and shouldn't be far apart.
            if nap.isCancelled { retries = Retries() }
        }
    }

    /// Waits for the user, with the ports still turned on.
    private func stop(_ alias: String, _ state: State) {
        tasks[alias] = nil
        states[alias] = state
    }

    /// Makes the open ports of a connection the ones that are turned on. One at a time for each host.
    private func match(_ alias: String) async {
        guard matching.insert(alias).inserted else { mustMatchAgain.insert(alias); return }
        defer { matching.remove(alias) }
        repeat {
            mustMatchAgain.remove(alias)
            guard let connection = connections[alias] else { return }
            let now = opened.filter { $0.alias == alias }, wish = wanted.filter { $0.alias == alias }
            for item in now.subtracting(wish) {
                try? await connection.remove(item.forward)
                opened.remove(item)
            }
            let new = wish.subtracting(now)
            guard !new.isEmpty else { continue }
            let listening = (try? await ListeningPorts.onThisMac()) ?? []
            for item in new.sorted(by: { $0.forward.port < $1.forward.port }) {
                guard connections[alias] === connection, wanted.contains(item) else { continue }
                if let problem = problem(of: item, listening) {
                    problems[item] = problem
                    continue
                }
                do {
                    try await connection.add(item.forward)
                    guard connections[alias] === connection else { return }
                    opened.insert(item)
                    problems[item] = nil
                } catch { if connections[alias] === connection { problems[item] = Problem(text: error.localizedDescription, otherPort: item.forward.kind != .remote && item.forward.port < 1024 ? listening.freePort(like: item.forward.port, except: usedPorts) : nil) } }
            }
        } while mustMatchAgain.contains(alias)
    }

    /// Another program has the port. It is never stopped.
    private func problem(of item: HostForward, _ listening: [ListeningPort]) -> Problem? {
        guard let other = listening.blocking(item.forward) else { return nil }
        let own = opened.first { $0 != item && $0.forward.kind != .remote && $0.forward.port == item.forward.port }
        let user = own.map { "Kitbag’s tunnel to “\($0.alias)”" } ?? other.program ?? "Another user’s program"
        return Problem(text: "\(user) already uses port \(item.forward.port).", otherPort: listening.freePort(like: item.forward.port, except: usedPorts))
    }

    /// A new network, waking up or a sign-in may help the ones that wait.
    func hurry() { naps.values.forEach { $0.cancel() } }

    /// Those that waited for a key in the vault.
    func vaultOpened() { for (alias, state) in states where state == .needsVault { open(alias, byUser: false) } }

    private func watchNetwork() {
        guard network == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in
                // Names can't be looked up right away.
                try? await Task.sleep(for: .seconds(1))
                self?.hurry()
            }
        }
        monitor.start(queue: .global(qos: .utility))
        network = monitor
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.hurry() } }
    }

    func closeAll() {
        for item in wanted where !configured.contains(item) && !starting.contains(item) && !added.contains(item) { added.append(item) }
        wanted = []
        for alias in Set(states.keys).union(tasks.keys) { close(alias) }
    }

    /// Without waiting for it.
    func quit() {
        tasks.values.forEach { $0.cancel() }
        connections.values.forEach { $0.stop() }
    }

    // MARK: Open ports

    /// Looks at the ports of a host, or of this Mac.
    func showPorts(of alias: String?) {
        if alias != portsHost { ports = nil }
        portsHost = alias
        portsProblem = nil
        portsTask?.cancel()
        portsTask = Task {
            let result: Result<[ListeningPort], Error>
            do {
                let found = if let alias { try await listPorts(alias) } else { try await ListeningPorts.onThisMac() }
                result = .success(found)
            } catch { result = .failure(error) }
            guard !Task.isCancelled else { return }
            portsTask = nil
            isLookingAtPorts = false
            switch result {
            case .success(let found): ports = found
            case .failure(let error): (ports, portsProblem) = (nil, error.localizedDescription)
            }
        }
        isLookingAtPorts = true
    }
    private(set) var isLookingAtPorts = false

    #if DEBUG
    var summary: String {
        hosts.map { host in
            "\(host.alias) \(states[host.alias].map { "\($0)" } ?? "off")\(troubles[host.alias].map { " (\($0))" } ?? ""): " + host.forwards.map { item in
                "\(item.forward.configLine.value)\(wanted.contains(item) ? " on" : "")\(opened.contains(item) ? " open" : "")\(starting.contains(item) ? " starts" : "")\(problems[item].map { " [\($0.text) \($0.otherPort ?? 0)]" } ?? "")"
            }.joined(separator: " | ")
        }.joined(separator: " || ") + " ports:\(portsHost ?? "mac") \(ports.map { "\($0.count)" } ?? "-") \(portsProblem ?? "")"
    }
    #endif
}

/// A tunnel that is being made.
struct TunnelDraft: Identifiable {
    let id = UUID()
    var alias = ""
    var kind = PortForward.Kind.local
    var port = ""
    var target = ""
    var startsWithApp = false

    /// `nil` while something is missing or wrong.
    var forward: PortForward? {
        // Only a number means the server itself, or this Mac.
        let target = target.trimmingCharacters(in: .whitespaces), words = [port.trimmingCharacters(in: .whitespaces)] + (kind == .dynamic ? [] : [Int(target) == nil ? target : "localhost:\(target)"])
        return PortForward(kind, words: words)
    }
}
