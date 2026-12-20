import AppKit
import Foundation
import GateCore

/// Owns the approval queue and ties together the hook server, the Orca poller,
/// the terminal bridge, hotkeys and the panel. All state lives on the main actor.
@MainActor
final class GateController: OrcaPollerDelegate {
    private struct HeldHook {
        let request: PermissionRequest
        let connection: HookConnection
        let arrival: Date
        var ownerKey: String?
    }

    private struct PollerItem {
        let agentKey: String
        let isPermission: Bool
        let summary: String
        let detail: String
    }

    private(set) var queue = ApprovalQueue()
    private var router = KeyRouter(expanded: false)
    private var hooks: [UUID: HeldHook] = [:]
    private var pollerItems: [UUID: PollerItem] = [:]
    private var answering: Set<UUID> = []
    private var lastCurrentID: UUID?
    private(set) var pausedUntil: Date?

    let poller: OrcaPoller
    var panel: GatePanel?
    var hotkeys: Hotkeys?
    /// Called after every visible state change (status item refresh).
    var onChange: (() -> Void)?

    /// Chat agents get an attention item only after this grace period, so a hook
    /// request that is about to arrive can claim the agent first.
    private let chatGrace: TimeInterval = 2

    init(poller: OrcaPoller) {
        self.poller = poller
        poller.delegate = self
    }

    var pendingCount: Int { queue.permissionCount + queue.attentionCount }
    var isPaused: Bool { pausedUntil.map { $0 > Date() } ?? false }

    /// All pending items, starting with the current one.
    var pendingItems: [Pending] {
        var copy = queue
        var items: [Pending] = []
        for _ in 0..<pendingCount {
            guard let item = copy.current else { break }
            items.append(item)
            copy.next()
        }
        return items
    }

    // MARK: Hook requests

    func hookArrived(_ request: PermissionRequest, connection: HookConnection) {
        if isPaused {
            Log.info("paused: passing through \(request.provider.rawValue) \(request.tool) request")
            connection.respond(status: 200, body: HTTPResponse.emptyJSON)
            return
        }
        guard !connection.closed else { return }
        let id = request.id
        let arrival = Date()
        hooks[id] = HeldHook(request: request, connection: connection, arrival: arrival)
        connection.onDisconnect = { [weak self] _ in
            guard let self, self.hooks[id] != nil else { return }
            Log.info("hook client disconnected (answered elsewhere): \(request.tool) \(request.summary)")
            self.hooks[id] = nil
            self.queue.remove(id: id)
            self.refresh()
        }
        // Held but NOT queued until an Orca agent owns it: an unowned request is
        // never shown, never counted and never reachable by hotkeys.
        Log.info("hook request held \(request.provider.rawValue) \(request.tool): \(request.summary) cwd=\(request.cwd)")
        tryOwn(id)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(HeadlessRule.window))
            self?.releaseIfHeadless(id)
        }
        refresh()
    }

    private func tryOwn(_ id: UUID) {
        guard var hook = hooks[id], hook.ownerKey == nil,
              Date().timeIntervalSince(hook.arrival) <= HeadlessRule.window
        else { return }
        let candidates = poller.agents.values.map { tracked in
            HeadlessRule.Candidate(
                key: tracked.key, provider: tracked.agent.provider, needsPerson: tracked.needsPerson,
                worktreePath: tracked.record.worktreePath, paneKey: tracked.agent.paneKey,
                needsSince: tracked.needsSince
            )
        }
        guard let owner = HeadlessRule.owner(
            provider: hook.request.provider, cwd: hook.request.cwd, paneKey: hook.request.paneKey,
            arrival: hook.arrival, candidates: candidates
        ) else { return }
        hook.ownerKey = owner
        hooks[id] = hook
        // The hook now covers this agent: drop screen-derived items for it.
        for (itemID, item) in pollerItems where item.agentKey == owner {
            removePollerItem(itemID)
        }
        queue.add(.permission(hook.request), at: hook.arrival)
        Log.info("hook request \(hook.request.tool) owned by \(poller.agent(forKey: owner)?.agent.title ?? owner)")
    }

    private func releaseIfHeadless(_ id: UUID) {
        guard let hook = hooks[id], hook.ownerKey == nil else { return }
        Log.info("released headless hook request (no Orca agent waiting within 6 s): \(hook.request.provider.rawValue) \(hook.request.tool) \(hook.request.summary) cwd=\(hook.request.cwd)")
        release(id)
        refresh()
    }

    /// Responds `{}` so the agent falls back to its own prompt.
    private func release(_ id: UUID) {
        guard let hook = hooks.removeValue(forKey: id) else { return }
        hook.connection.respond(status: 200, body: HTTPResponse.emptyJSON)
        queue.remove(id: id)
    }

    func releaseAll() {
        for id in Array(hooks.keys) { release(id) }
    }

    // MARK: Pause

    func pause(minutes: Double) {
        pausedUntil = Date().addingTimeInterval(minutes * 60)
        Log.info("paused for \(Int(minutes)) min")
        releaseAll()
        queue = ApprovalQueue()
        pollerItems.removeAll()
        refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + minutes * 60 + 0.5) { [weak self] in
            MainActor.assumeIsolated { self?.expirePause() }
        }
    }

    func resume() {
        pausedUntil = nil
        Log.info("resumed")
        refresh()
    }

    private func expirePause() {
        guard let pausedUntil, pausedUntil <= Date() else { return }
        resume()
    }

    // MARK: OrcaPollerDelegate

    func pollerDidUpdate(_ poller: OrcaPoller) {
        expirePause()
        for (id, hook) in hooks where hook.ownerKey == nil { tryOwn(id) }
        guard !isPaused else { return }

        let now = Date()
        for tracked in poller.agents.values where tracked.needsPerson && !tracked.isTerminal {
            guard let since = tracked.needsSince, now.timeIntervalSince(since) >= chatGrace,
                  !hooks.values.contains(where: { $0.ownerKey == tracked.key }),
                  !pollerItems.values.contains(where: { $0.agentKey == tracked.key })
            else { continue }
            let prompt = tracked.record.lastMessage.flatMap { $0.isEmpty ? nil : $0 } ?? "Waiting for you"
            addAttention(for: tracked, prompt: prompt, detail: tracked.record.lastMessage ?? "")
        }
        refresh()
    }

    func poller(_ poller: OrcaPoller, agentNeedsPerson agent: TrackedAgent) {
        Log.info("agent needs person: \(agent.agent.provider.rawValue) \(agent.agent.kind) \(agent.agent.title)")
    }

    func poller(_ poller: OrcaPoller, agentDoneWaiting agent: TrackedAgent) {
        for (id, item) in pollerItems where item.agentKey == agent.key {
            removePollerItem(id)
        }
        refresh()
    }

    func poller(_ poller: OrcaPoller, shouldReadScreenOf agent: TrackedAgent) -> Bool {
        !isPaused && !hooks.values.contains { $0.ownerKey == agent.key }
    }

    func poller(_ poller: OrcaPoller, agent: TrackedAgent, screen: String, prompt: ScreenPrompt, handle: String) {
        guard !isPaused, !hooks.values.contains(where: { $0.ownerKey == agent.key }) else { return }
        switch prompt {
        case let .permission(summary, _, _):
            if pollerItems.values.contains(where: { $0.agentKey == agent.key && $0.isPermission && $0.summary == summary }) {
                return
            }
            for (id, item) in pollerItems where item.agentKey == agent.key {
                removePollerItem(id)
            }
            let request = PermissionRequest(
                provider: agent.agent.provider, sessionID: agent.agent.orcaSessionId,
                cwd: agent.record.worktreePath ?? "", tool: "Terminal", summary: summary, detail: screen,
                source: .terminal(handle: handle, environment: agent.environment), paneKey: agent.agent.paneKey
            )
            pollerItems[request.id] = PollerItem(agentKey: agent.key, isPermission: true, summary: summary, detail: screen)
            queue.add(.permission(request))
            Log.info("terminal permission: \(agent.agent.title): \(summary)")
        case let .question(text):
            addAttention(for: agent, prompt: text, detail: screen)
        case .none:
            let prompt = agent.record.lastMessage.flatMap { $0.isEmpty ? nil : $0 } ?? "Waiting for you"
            addAttention(for: agent, prompt: prompt, detail: screen)
        }
        refresh()
    }

    private func addAttention(for agent: TrackedAgent, prompt: String, detail: String) {
        if let existing = pollerItems.first(where: { $0.value.agentKey == agent.key }),
           !existing.value.isPermission, existing.value.summary == prompt {
            return
        }
        for (id, item) in pollerItems where item.agentKey == agent.key {
            removePollerItem(id)
        }
        pollerItems[agent.agent.id] = PollerItem(agentKey: agent.key, isPermission: false, summary: prompt, detail: detail)
        queue.add(.attention(agent.agent, prompt: prompt))
    }

    private func removePollerItem(_ id: UUID) {
        pollerItems[id] = nil
        queue.remove(id: id)
    }

    // MARK: Keys and actions

    func handle(_ key: Key) {
        perform(router.route(key, queue: queue))
    }

    func perform(_ action: Action) {
        switch action {
        case let .approve(id): answer(id, allow: true)
        case let .deny(id): answer(id, allow: false)
        case .next: queue.next()
        case .expand: router.expanded = true
        case .collapse: router.expanded = false
        case .openThread: openCurrent()
        case .passThrough, .none: break
        }
        refresh()
    }

    func select(_ target: Pending) {
        let id = Self.id(of: target)
        for _ in 0..<pendingCount {
            if let current = queue.current, Self.id(of: current) == id { break }
            queue.next()
        }
        refresh()
    }

    private func answer(_ id: UUID, allow: Bool) {
        if let held = hooks[id] {
            // Only owned (queued) hook requests can be answered.
            guard held.ownerKey != nil else { return }
            let hook = hooks.removeValue(forKey: id)!
            let body = hook.request.provider == .codex
                ? HookPayload.codexDecision(allow: allow, reason: allow ? nil : "Denied in Orca Gate")
                : HookPayload.claudeDecision(allow: allow, reason: allow ? nil : "Denied in Orca Gate")
            hook.connection.respond(status: 200, body: body)
            queue.remove(id: id)
            Log.info("\(allow ? "approved" : "denied") hook \(hook.request.tool): \(hook.request.summary)")
            return
        }
        guard case let .permission(request)? = queue.current, request.id == id,
              case .terminal = request.source, !answering.contains(id)
        else { return }
        answering.insert(id)
        let agentKey = pollerItems[id]?.agentKey
        Task {
            let outcome = await TerminalBridge.answer(request, allow: allow)
            answering.remove(id)
            switch outcome {
            case .sent, .stale:
                removePollerItem(id)
                // Give the terminal a moment to repaint before reading it again.
                if let agentKey { poller.deferScreenRead(forKey: agentKey) }
            case .failed:
                Log.error("could not answer terminal prompt \(request.summary); left in queue")
            }
            refresh()
        }
    }

    func openCurrent() {
        guard let current = queue.current else { return }
        open(current)
    }

    func open(_ item: Pending) {
        switch item {
        case let .permission(request):
            if case let .terminal(handle, environment) = request.source {
                Task { await TerminalBridge.openThread(handle: handle, environment: environment) }
            } else if let key = hooks[request.id]?.ownerKey {
                openAgent(key: key)
            } else {
                TerminalBridge.activateOrca()
            }
        case let .attention(agent, _):
            if let tracked = poller.agent(withID: agent.id) {
                openAgent(key: tracked.key)
            } else {
                TerminalBridge.activateOrca()
            }
        }
    }

    private func openAgent(key: String) {
        guard let tracked = poller.agent(forKey: key), tracked.isTerminal else {
            TerminalBridge.activateOrca()
            return
        }
        Task {
            let handle = await poller.resolveHandle(forKey: key)
            await TerminalBridge.openThread(handle: handle, environment: tracked.environment)
        }
    }

    // MARK: Presentation

    private func refresh() {
        let current = queue.current
        let currentID = current.map(Self.id(of:))
        if currentID != lastCurrentID {
            router.expanded = false
            lastCurrentID = currentID
        }
        hotkeys?.register(router.registeredKeys(queue: queue))
        if let current {
            panel?.show(state(for: current))
        } else {
            panel?.hide()
        }
        onChange?()
    }

    private func state(for item: Pending) -> PanelState {
        let isPermission: Bool
        if case .permission = item { isPermission = true } else { isPermission = false }
        var hints: [PanelState.Hint] = isPermission
            ? [.init(keys: "⌥↩", label: "Approve"), .init(keys: "⌥⌫", label: "Deny")]
            : [.init(keys: "⌥↩", label: "Open")]
        if pendingCount > 1 { hints.append(.init(keys: "⌥⇥", label: "Next")) }
        hints.append(router.expanded ? .init(keys: "⌥↑", label: "Less") : .init(keys: "⌥↓", label: "Details"))
        hints.append(.init(keys: "⌥O", label: "Open thread"))
        if router.expanded, isPermission { hints.append(.init(keys: "Esc", label: "Deny")) }

        switch item {
        case let .permission(request):
            let tracked = agentFor(request)
            let workspace = tracked?.agent.workspace
                ?? (request.cwd.isEmpty ? "" : URL(fileURLWithPath: request.cwd).lastPathComponent)
            let detail = pollerItems[request.id]?.detail ?? request.detail
            return PanelState(
                kind: .permission, provider: request.provider.rawValue, workspace: workspace,
                host: poller.hostName(for: tracked?.environment ?? environment(of: request)),
                title: tracked?.agent.title ?? "", tool: request.tool, summary: request.summary,
                detail: detail, count: pendingCount, expanded: router.expanded, hints: hints
            )
        case let .attention(agent, prompt):
            let tracked = poller.agent(withID: agent.id)
            return PanelState(
                kind: .attention, provider: agent.provider.rawValue, workspace: agent.workspace ?? "",
                host: poller.hostName(for: tracked?.environment), title: agent.title, tool: "",
                summary: prompt, detail: pollerItems[agent.id]?.detail ?? prompt,
                count: pendingCount, expanded: router.expanded, hints: hints
            )
        }
    }

    private func agentFor(_ request: PermissionRequest) -> TrackedAgent? {
        if let key = hooks[request.id]?.ownerKey ?? pollerItems[request.id]?.agentKey {
            return poller.agent(forKey: key)
        }
        return nil
    }

    private func environment(of request: PermissionRequest) -> String? {
        if case let .terminal(_, environment) = request.source { return environment }
        return nil
    }

    static func id(of item: Pending) -> UUID {
        switch item {
        case let .permission(request): return request.id
        case let .attention(agent, _): return agent.id
        }
    }

    static func title(of item: Pending) -> String {
        switch item {
        case let .permission(request):
            return "\(request.provider.rawValue): \(request.tool) \(request.summary)"
        case let .attention(agent, prompt):
            return "\(agent.provider.rawValue): \(agent.title.isEmpty ? prompt : agent.title)"
        }
    }
}
