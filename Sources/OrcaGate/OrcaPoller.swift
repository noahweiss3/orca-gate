import Foundation
import GateCore

/// An Orca agent as tracked across polls. `agent.id` stays stable for the life of
/// the agent so queue items keyed on it (Pending.attention) do not churn.
struct TrackedAgent {
    let key: String
    var agent: OrcaAgent
    var record: OrcaAgentRecord
    let environment: String?
    var needsSince: Date?
    var handle: String?
    var lastScreenRead: Date?

    var needsPerson: Bool { agent.needsPerson }
    var isTerminal: Bool { agent.kind == "terminal" }
}

@MainActor
protocol OrcaPollerDelegate: AnyObject {
    /// After every successful merge of fresh agent data.
    func pollerDidUpdate(_ poller: OrcaPoller)
    func poller(_ poller: OrcaPoller, agentNeedsPerson agent: TrackedAgent)
    func poller(_ poller: OrcaPoller, agentDoneWaiting agent: TrackedAgent)
    /// Whether a blocked terminal agent's screen should be read (false while a hook covers it).
    func poller(_ poller: OrcaPoller, shouldReadScreenOf agent: TrackedAgent) -> Bool
    func poller(_ poller: OrcaPoller, agent: TrackedAgent, screen: String, prompt: ScreenPrompt, handle: String)
    /// Whether a waiting chat should be read for a pending approval.
    func poller(_ poller: OrcaPoller, shouldReadApprovalOf agent: TrackedAgent) -> Bool
    /// The outer nil means the read failed; the inner one, that nothing is pending.
    func poller(_ poller: OrcaPoller, agent: TrackedAgent, pendingApproval: String??)
}

@MainActor
final class OrcaPoller {
    weak var delegate: OrcaPollerDelegate?
    private(set) var agents: [String: TrackedAgent] = [:]

    private var timer: Timer?
    private var localRunning = false
    private var remoteRunning: Set<String> = []
    private var environmentsRunning = false
    private var environments: [OrcaEnvironment] = []
    private var lastEnvironmentRefresh = Date.distantPast
    private var lastRemotePoll: [String: Date] = [:]
    private var backoffUntil: [String: Date] = [:]
    private var reading: Set<String> = []

    private let localInterval: TimeInterval = 1
    private let remoteInterval: TimeInterval = 10
    private let backoff: TimeInterval = 60
    private let screenInterval: TimeInterval = 3

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: localInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        tick()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func agent(forKey key: String) -> TrackedAgent? { agents[key] }

    func agent(withID id: UUID) -> TrackedAgent? {
        agents.values.first { $0.agent.id == id }
    }

    func deferScreenRead(forKey key: String) {
        agents[key]?.lastScreenRead = Date()
    }

    /// Display name of a saved environment, or "local".
    func hostName(for environment: String?) -> String {
        guard let environment else { return "local" }
        return environments.first { $0.id == environment }?.name ?? environment
    }

    private func tick() {
        pollLocal()
        let now = Date()
        if now.timeIntervalSince(lastEnvironmentRefresh) >= remoteInterval {
            lastEnvironmentRefresh = now
            refreshEnvironments()
        }
        for environment in environments {
            let id = environment.id
            guard !remoteRunning.contains(id),
                  (backoffUntil[id] ?? .distantPast) <= now,
                  now.timeIntervalSince(lastRemotePoll[id] ?? .distantPast) >= remoteInterval
            else { continue }
            lastRemotePoll[id] = now
            pollRemote(id)
        }
        readScreens()
        readApprovals()
    }

    // MARK: Agent lists

    private func pollLocal() {
        guard !localRunning else { return }
        localRunning = true
        Task {
            let result = await OrcaCLI.run(["agent", "list", "--json"])
            localRunning = false
            switch result {
            case let .success(data):
                merge(OrcaDetails.parseAgentRecords(data), environment: nil)
            case let .failure(error):
                Log.debug("poll local: \(error)")
            }
        }
    }

    private func refreshEnvironments() {
        guard !environmentsRunning else { return }
        environmentsRunning = true
        Task {
            let result = await OrcaCLI.run(["environment", "list", "--json"])
            environmentsRunning = false
            switch result {
            case let .success(data):
                let fresh = OrcaDetails.parseEnvironments(data)
                let ids = Set(fresh.map(\.id))
                for gone in environments where !ids.contains(gone.id) {
                    merge([], environment: gone.id)
                }
                environments = fresh
            case let .failure(error):
                Log.error("environment list: \(error)")
            }
        }
    }

    private func pollRemote(_ id: String) {
        remoteRunning.insert(id)
        Task {
            let result = await OrcaCLI.run(OrcaCLI.withEnvironment(["agent", "list", "--json"], id))
            remoteRunning.remove(id)
            switch result {
            case let .success(data):
                merge(OrcaDetails.parseAgentRecords(data), environment: id)
            case let .failure(error):
                Log.error("agent list for environment \(id) failed, backing off 60 s: \(error)")
                backoffUntil[id] = Date().addingTimeInterval(backoff)
            }
        }
    }

    private func merge(_ records: [OrcaAgentRecord], environment: String?) {
        let now = Date()
        var seen: Set<String> = []
        var became: [TrackedAgent] = []
        var left: [TrackedAgent] = []

        for record in records {
            let key = (environment ?? "local") + "|" + record.key
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            if var tracked = agents[key] {
                let wasWaiting = tracked.needsPerson
                tracked.agent = Self.restamp(record.agent, id: tracked.agent.id)
                tracked.record = record
                if tracked.needsPerson, !wasWaiting {
                    tracked.needsSince = now
                    tracked.lastScreenRead = nil
                    became.append(tracked)
                } else if !tracked.needsPerson, wasWaiting {
                    tracked.needsSince = nil
                    left.append(tracked)
                }
                agents[key] = tracked
            } else {
                let tracked = TrackedAgent(
                    key: key, agent: record.agent, record: record, environment: environment,
                    needsSince: record.agent.needsPerson ? now : nil
                )
                agents[key] = tracked
                if tracked.needsPerson { became.append(tracked) }
            }
        }
        for (key, tracked) in agents where tracked.environment == environment && !seen.contains(key) {
            agents[key] = nil
            if tracked.needsPerson { left.append(tracked) }
        }

        for tracked in left { delegate?.poller(self, agentDoneWaiting: tracked) }
        for tracked in became { delegate?.poller(self, agentNeedsPerson: tracked) }
        delegate?.pollerDidUpdate(self)
    }

    private static func restamp(_ agent: OrcaAgent, id: UUID) -> OrcaAgent {
        OrcaAgent(
            id: id, orcaSessionId: agent.orcaSessionId, kind: agent.kind, provider: agent.provider,
            state: agent.state, hostId: agent.hostId, paneKey: agent.paneKey, title: agent.title,
            workspace: agent.workspace, updatedAt: agent.updatedAt
        )
    }

    // MARK: Chat approvals

    /// Re-reads waiting chats, since one approval can follow another without the
    /// agent's state changing. Remote hosts are read less often.
    private func readApprovals() {
        let now = Date()
        for (key, tracked) in agents where tracked.needsPerson && !tracked.isTerminal {
            let interval = tracked.environment == nil ? screenInterval : remoteInterval
            guard !reading.contains(key),
                  now.timeIntervalSince(tracked.lastScreenRead ?? .distantPast) >= interval,
                  delegate?.poller(self, shouldReadApprovalOf: tracked) ?? false
            else { continue }
            agents[key]?.lastScreenRead = now
            reading.insert(key)
            Task {
                defer { reading.remove(key) }
                let approval = await TerminalBridge.readApproval(
                    sessionID: tracked.agent.orcaSessionId, environment: tracked.environment
                )
                guard let current = agents[key], current.needsPerson else { return }
                delegate?.poller(self, agent: current, pendingApproval: approval)
            }
        }
    }

    // MARK: Terminal screens

    private func readScreens() {
        let now = Date()
        for (key, tracked) in agents where tracked.needsPerson && tracked.isTerminal {
            guard !reading.contains(key),
                  now.timeIntervalSince(tracked.lastScreenRead ?? .distantPast) >= screenInterval,
                  delegate?.poller(self, shouldReadScreenOf: tracked) ?? false
            else { continue }
            agents[key]?.lastScreenRead = now
            reading.insert(key)
            Task {
                defer { reading.remove(key) }
                guard let handle = await resolveHandle(forKey: key),
                      let screen = await Self.readScreen(handle: handle, environment: tracked.environment),
                      let current = agents[key], current.needsPerson
                else { return }
                delegate?.poller(self, agent: current, screen: screen, prompt: ScreenClassifier.classify(screen), handle: handle)
            }
        }
    }

    /// Finds (and caches) the terminal handle for a terminal agent. Best effort.
    func resolveHandle(forKey key: String) async -> String? {
        guard let tracked = agents[key], tracked.isTerminal else { return nil }
        if let handle = tracked.handle { return handle }
        let result = await OrcaCLI.run(OrcaCLI.withEnvironment(["terminal", "list", "--json"], tracked.environment))
        guard case let .success(data) = result else {
            if case let .failure(error) = result { Log.error("terminal list: \(error)") }
            return nil
        }
        let handle = OrcaDetails.terminalHandle(
            for: tracked.agent, worktreePath: tracked.record.worktreePath,
            terminals: OrcaAgents.parseTerminals(data), paneKeys: OrcaDetails.terminalPaneKeys(data)
        )
        if let handle { agents[key]?.handle = handle } else {
            Log.info("no terminal handle found for agent \(tracked.agent.title) (\(key))")
        }
        return handle
    }

    static func readScreen(handle: String, environment: String?) async -> String? {
        let arguments = OrcaCLI.withEnvironment(
            ["terminal", "read", "--terminal", handle, "--screen", "--json"], environment
        )
        switch await OrcaCLI.run(arguments) {
        case let .success(data):
            return OrcaDetails.screenText(data)
        case let .failure(error):
            Log.error("terminal read \(handle): \(error)")
            return nil
        }
    }
}
