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
        /// The sending process; nil while it is being looked up.
        var origin: HookOrigin?
    }

    private struct PollerItem {
        let agentKey: String
        let isPermission: Bool
        let summary: String
        let detail: String
        var created = Date()
    }

    private(set) var queue = ApprovalQueue()
    private var router = KeyRouter(expanded: false)
    private var hooks: [UUID: HeldHook] = [:]
    private var pollerItems: [UUID: PollerItem] = [:]
    private var answering: Set<UUID> = []
    private var lastCurrentID: UUID?
    /// Dismissed or opened attention items, kept across restarts. Hidden until the
    /// agent asks something else or stops waiting.
    private var dismissed = GateSettings.dismissedPrompts {
        didSet { if dismissed != oldValue { GateSettings.dismissedPrompts = dismissed } }
    }
    /// Terminal permission prompts closed from the panel: agent key to prompt summary.
    /// Hidden until that terminal shows a different prompt or the agent stops waiting.
    private var closedScreenPrompts: [String: String] = [:]
    /// Agents whose hook request was handed back to the native prompt from the panel.
    /// The prompt Orca then shows for that request stays off the panel.
    private var releasedToNative: [String: Date] = [:]
    /// What each waiting chat wants permission for, by agent key. A key with a nil
    /// value was read and has nothing pending; a missing key has not been read yet.
    private var approvals: [String: String?] = [:]
    /// Cached `orca agent read` transcripts keyed by Orca session ID.
    private var chatTranscripts: [String: String] = [:]
    private var loadingChats: Set<String> = []
    private var sendingChats: Set<String> = []
    private var chatErrors: [String: String] = [:]
    private(set) var pausedUntil: Date?
    /// Docked to the screen edge as a tab, remembered only until the queue empties.
    private var dock = DockState()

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
    var isDocked: Bool { dock.docked }

    /// What a new request does while docked (Settings > When a new request arrives).
    var arrivalBehavior: DockState.Arrival {
        get { dock.arrival }
        set { dock.arrival = newValue }
    }

    /// Which dock tab design to draw (Settings > Dock tab style). Applies live.
    var dockStyle: DockStyle = .pill {
        didSet { if dockStyle != oldValue { refresh() } }
    }
    /// Settings > Open chat threads in a new window. Default: on.
    var openChatInNewWindow = true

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
        // Orca answers bypass chats by itself, so a card here would only go stale.
        if request.bypassesPermissions {
            Log.info("bypass mode: passing through \(request.provider.rawValue) \(request.tool) request")
            connection.respond(status: 200, body: HTTPResponse.emptyJSON)
            return
        }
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
        if let port = connection.clientPort {
            Task { [weak self] in
                let origin = await HookOriginLookup.origin(clientPort: port)
                guard let self, self.hooks[id] != nil else { return }
                self.hooks[id]?.origin = origin
                self.tryOwn(id)
                self.refresh()
            }
        } else {
            hooks[id]?.origin = .other
            tryOwn(id)
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(HeadlessRule.window))
            self?.releaseIfHeadless(id)
        }
        refresh()
    }

    private func tryOwn(_ id: UUID) {
        guard var hook = hooks[id], hook.ownerKey == nil, let origin = hook.origin,
              Date().timeIntervalSince(hook.arrival) <= HeadlessRule.window
        else { return }
        let candidates = poller.agents.values.map { tracked in
            HeadlessRule.Candidate(
                key: tracked.key, provider: tracked.agent.provider, needsPerson: tracked.needsPerson,
                worktreePath: tracked.record.worktreePath, paneKey: tracked.agent.paneKey,
                needsSince: tracked.needsSince
            )
        }
        let match: String?
        if case let .orcaChat(scratchID?) = origin {
            match = chatOwner(scratchID: scratchID, provider: hook.request.provider)
        } else {
            match = HeadlessRule.owner(
                provider: hook.request.provider, cwd: hook.request.cwd, paneKey: hook.request.paneKey,
                arrival: hook.arrival, candidates: candidates
            )
        }
        guard let owner = match else { return }
        hook.ownerKey = owner
        hooks[id] = hook
        // The hook now covers this agent: drop screen-derived items for it.
        for (itemID, item) in pollerItems where item.agentKey == owner {
            removePollerItem(itemID)
        }
        queue.add(.permission(hook.request), at: hook.arrival)
        Log.info("hook request \(hook.request.tool) owned by \(poller.agent(forKey: owner)?.agent.title ?? owner)")
    }

    /// The waiting Orca chat whose own process sent this hook. A chat that is not waiting
    /// never owns one: Orca may already have answered it, and the card would go stale.
    private func chatOwner(scratchID: String, provider: Provider) -> String? {
        let chats = poller.agents.values.filter {
            $0.needsPerson && !$0.isTerminal && $0.environment == nil && $0.agent.provider == provider
        }
        return chats.first { HookOrigin.scratchID(scratchID, matchesPaneKey: $0.agent.paneKey ?? "") }?.key
    }

    /// Whether the agent's current prompt is the one just handed back from the panel.
    private func isReleasedToNative(_ tracked: TrackedAgent) -> Bool {
        guard let released = releasedToNative[tracked.key] else { return false }
        if let since = tracked.needsSince, since.timeIntervalSince(released) <= 10 { return true }
        releasedToNative[tracked.key] = nil
        return false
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
        // Also covers agents that stopped waiting while the app was closed.
        for tracked in poller.agents.values where !tracked.needsPerson {
            dismissed.forget(session: tracked.agent.orcaSessionId)
        }
        guard !isPaused else { return }

        let now = Date()
        for tracked in poller.agents.values where tracked.needsPerson && !tracked.isTerminal {
            guard let since = tracked.needsSince, now.timeIntervalSince(since) >= chatGrace,
                  let approval = approvals[tracked.key],
                  !hooks.values.contains(where: { $0.ownerKey == tracked.key }),
                  !isReleasedToNative(tracked)
            else { continue }
            let prompt = approval ?? Self.prompt(of: tracked)
            guard !pollerItems.values.contains(where: { $0.agentKey == tracked.key && $0.summary == prompt }) else { continue }
            addAttention(for: tracked, prompt: prompt, detail: tracked.record.lastMessage ?? "")
        }
        refresh()
    }

    func poller(_ poller: OrcaPoller, agentNeedsPerson agent: TrackedAgent) {
        Log.info("agent needs person: \(agent.agent.provider.rawValue) \(agent.agent.kind) \(agent.agent.title)")
    }

    func poller(_ poller: OrcaPoller, agentDoneWaiting agent: TrackedAgent) {
        dismissed.forget(session: agent.agent.orcaSessionId)
        closedScreenPrompts[agent.key] = nil
        releasedToNative[agent.key] = nil
        approvals[agent.key] = nil
        // Answered in Orca itself: Claude does not always hang up the hook, so drop it here.
        for (id, hook) in hooks where hook.ownerKey == agent.key && hook.request.provider.canBeAnsweredWhileHookIsHeld {
            Log.info("answered in Orca; dropping card: \(hook.request.tool) \(hook.request.summary)")
            release(id)
        }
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
        // Closed from the panel: whatever that prompt looks like on screen, keep it off.
        if isReleasedToNative(agent) { return }
        switch prompt {
        case let .permission(summary, _, _):
            if let closed = closedScreenPrompts[agent.key] {
                if closed == summary { return }
                closedScreenPrompts[agent.key] = nil
            }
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
            addAttention(for: agent, prompt: Self.prompt(of: agent), detail: screen)
        }
        refresh()
    }

    func poller(_ poller: OrcaPoller, shouldReadApprovalOf agent: TrackedAgent) -> Bool {
        !isPaused && !hooks.values.contains { $0.ownerKey == agent.key }
    }

    func poller(_ poller: OrcaPoller, agent: TrackedAgent, pendingApproval: String??) {
        // A failed read keeps what we knew; a first failed read still lets the card show.
        let approval = pendingApproval ?? approvals[agent.key] ?? nil
        if let known = approvals[agent.key], known == approval { return }
        approvals[agent.key] = .some(approval)
        if approval != nil { Log.info("chat wants permission: \(agent.agent.title)") }
        pollerDidUpdate(poller)
    }

    private static func prompt(of tracked: TrackedAgent) -> String {
        tracked.record.lastMessage.flatMap { $0.isEmpty ? nil : $0 } ?? "Waiting for you"
    }

    private func addAttention(for agent: TrackedAgent, prompt: String, detail: String) {
        let session = agent.agent.orcaSessionId
        if dismissed.suppresses(session: session, prompt: prompt) { return }
        if let existing = pollerItems.first(where: { $0.value.agentKey == agent.key }),
           !existing.value.isPermission, existing.value.summary == prompt {
            return
        }
        for (id, item) in pollerItems where item.agentKey == agent.key {
            removePollerItem(id)
        }
        // The card's age is the agent's, not how long ago Orca Gate noticed it.
        pollerItems[agent.agent.id] = PollerItem(
            agentKey: agent.key, isPermission: false, summary: prompt, detail: detail,
            created: OrcaDetails.updatedDate(agent.agent.updatedAt) ?? Date()
        )
        queue.add(.attention(agent.agent, prompt: prompt))
    }

    private func removePollerItem(_ id: UUID) {
        pollerItems[id] = nil
        queue.remove(id: id)
    }

    // MARK: Keys and actions

    func handle(_ command: GateCommand) {
        switch command {
        case let .key(key):
            // Never act on cards the user cannot see. These keys are not registered
            // while docked; this guards the panel buttons and any queued press too.
            guard !dock.docked else { return }
            perform(router.route(key, queue: queue))
        case .clearAll:
            guard !dock.docked else { return }
            clearAll(from: "hotkey or panel")
        case .dock: dockPanel()
        case .undock: undockPanel()
        }
    }

    // MARK: Dock

    /// Collapses the stack to the edge tab. Only Option-Left stays registered.
    func dockPanel() {
        guard dock.dock() else { return }
        Log.info("docked panel to the side with \(pendingCount) pending")
        refresh()
    }

    func undockPanel() {
        guard dock.undock() else { return }
        Log.info("undocked panel")
        refresh()
    }

    // MARK: Clear all

    /// Clears every card without approving or denying anything: hook permissions are
    /// released with `{}` so the agent's own prompt decides (the X button's path),
    /// terminal permissions are dropped without sending keys, and attention items
    /// are dismissed until their agent changes.
    func clearAll(from origin: String) {
        let items = pendingItems
        guard !items.isEmpty else { return }
        var released = 0
        var dropped = 0
        var dismissedCount = 0
        for item in items {
            switch close(item) {
            case .released: released += 1
            case .dropped: dropped += 1
            case .dismissed: dismissedCount += 1
            }
        }
        Log.info("clear all (\(origin)): released \(released) hook request(s) to native prompts, dropped \(dropped) terminal prompt(s), dismissed \(dismissedCount) attention item(s); nothing approved or denied")
        refresh()
    }

    func perform(_ action: Action) {
        switch action {
        case let .approve(id): answer(id, allow: true)
        case let .deny(id): answer(id, allow: false)
        case .next: queue.next()
        case .expand:
            router.expanded = true
            loadCurrentChatTranscriptIfNeeded()
        case .collapse: router.expanded = false
        case .openThread: openCurrent()
        case let .dismiss(session): dismiss(session: session)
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

    /// Drops an attention item without answering; it returns only for a new prompt.
    private func dismiss(session: String, reason: String = "dismissed") {
        guard let agent = queue.removeAttention(sessionID: session) else { return }
        dismissed.add(session: session, prompt: pollerItems[agent.id]?.summary ?? "")
        pollerItems[agent.id] = nil
        chatTranscripts[session] = nil
        chatErrors[session] = nil
        sendingChats.remove(session)
        Log.info("\(reason) attention item: \(agent.provider.rawValue) \(agent.title)")
    }

    private func loadCurrentChatTranscriptIfNeeded() {
        guard case let .attention(agent, _)? = queue.current,
              let tracked = poller.agent(withID: agent.id), !tracked.isTerminal
        else { return }
        let session = agent.orcaSessionId
        guard !session.isEmpty, chatTranscripts[session] == nil, !loadingChats.contains(session) else { return }
        loadingChats.insert(session)
        let environment = tracked.environment
        Task {
            let transcript = await TerminalBridge.readChat(sessionID: session, environment: environment)
            loadingChats.remove(session)
            if let transcript {
                chatTranscripts[session] = transcript
                refresh()
            }
        }
    }

    /// Sends an inline reply typed into an expanded chat attention card.
    func sendReply(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              case let .attention(agent, _)? = queue.current,
              let tracked = poller.agent(withID: agent.id), !tracked.isTerminal
        else { return }
        let session = agent.orcaSessionId
        guard !sendingChats.contains(session) else { return }
        sendingChats.insert(session)
        chatErrors[session] = nil
        refresh()
        let environment = tracked.environment
        Task {
            let ok = await TerminalBridge.sendChat(sessionID: session, environment: environment, text: trimmed)
            sendingChats.remove(session)
            if ok {
                dismiss(session: session, reason: "replied inline to")
            } else {
                chatErrors[session] = "Could not send reply. Try again or open the thread."
            }
            refresh()
        }
    }

    /// The panel's close button. Attention items are dismissed; hook permissions are
    /// released with `{}` so the agent's own prompt decides (as for headless requests);
    /// terminal permissions are hidden until that terminal shows a different prompt.
    func closeCurrent() {
        guard let current = queue.current else { return }
        close(current)
        refresh()
    }

    private enum CloseOutcome { case released, dropped, dismissed }

    /// Removes one item without answering it. Shared by the X button and Clear all.
    @discardableResult
    private func close(_ item: Pending) -> CloseOutcome {
        switch item {
        case let .attention(agent, _):
            dismiss(session: agent.orcaSessionId)
            return .dismissed
        case let .permission(request):
            if let hook = hooks[request.id] {
                if let owner = hook.ownerKey { releasedToNative[owner] = Date() }
                Log.info("closed from panel; released hook to native prompt: \(request.tool) \(request.summary)")
                release(request.id)
                return .released
            } else if let item = pollerItems[request.id] {
                closedScreenPrompts[item.agentKey] = item.summary
                Log.info("closed terminal permission from panel: \(item.summary)")
                removePollerItem(request.id)
            } else {
                queue.remove(id: request.id)
            }
            return .dropped
        }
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
                // The thread shows the same prompt, so the card has done its job.
                close(item)
                openAgent(key: key)
            } else {
                TerminalBridge.activateOrca()
            }
        case let .attention(agent, _):
            let tracked = poller.agent(withID: agent.id)
            if let tracked {
                openAgent(key: tracked.key)
            } else {
                TerminalBridge.activateOrca()
            }
            // A permission card stays until Orca says it was answered: the jump may not
            // land on the thread, and the card is what shows the pending command.
            if let tracked, pendingApproval(of: tracked) != nil {
                Log.info("opened thread, keeping permission card: \(agent.title)")
                return
            }
            // The person is on their way to the thread, so the card has done its job.
            dismiss(session: agent.orcaSessionId, reason: "opened")
            refresh()
        }
    }

    private func pendingApproval(of tracked: TrackedAgent) -> String? {
        approvals[tracked.key] ?? nil
    }

    private func openAgent(key: String) {
        guard let tracked = poller.agent(forKey: key) else {
            TerminalBridge.activateOrca()
            return
        }
        if tracked.isTerminal {
            Task {
                let handle = await poller.resolveHandle(forKey: key)
                await TerminalBridge.openThread(handle: handle, environment: tracked.environment)
            }
        } else {
            let hostName = tracked.environment.map { poller.hostName(for: $0) }
            let newWindow = openChatInNewWindow
            Task {
                await TerminalBridge.openWorktree(
                    selector: tracked.record.worktreeSelector,
                    environment: tracked.environment,
                    hostName: hostName,
                    newWindow: newWindow
                )
            }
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
        let change = dock.sync(pending: Set(pendingItems.map(Self.id(of:))))
        switch change {
        case .undockedForArrival: Log.info("new request arrived; undocked panel")
        case .arrivedWhileDocked: Log.info("new request arrived; staying docked (\(pendingCount) pending)")
        case .reset: Log.info("queue empty; dock tab hidden")
        case .none: break
        }
        hotkeys?.register(liveCommands())
        if let current {
            panel?.show(state(for: current))
            if change == .arrivedWhileDocked { panel?.pulse() }
        } else {
            panel?.hide()
        }
        onChange?()
    }

    /// Hotkeys to grab right now. Docked: only Option-Left, since the user cannot see
    /// what the action keys would approve, deny or dismiss. Showing: the router's keys
    /// plus Clear all and Dock. Empty queue: nothing.
    private func liveCommands() -> Set<GateCommand> {
        guard pendingCount > 0 else { return [] }
        if dock.docked { return [.undock] }
        let keys = dock.allowedKeys(router.registeredKeys(queue: queue))
        return Set(keys.map(GateCommand.key)).union([.clearAll, .dock])
    }

    private func state(for item: Pending) -> PanelState {
        let isPermission: Bool
        if case .permission = item { isPermission = true } else { isPermission = false }
        var hints: [PanelState.Hint] = isPermission
            ? [.init(keys: "⌥↩", label: "Approve"), .init(keys: "⌥⌫", label: "Deny")]
            : [.init(keys: "⌥↩", label: "Open"), .init(keys: "⌥⌫", label: "Dismiss")]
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
                detail: detail, count: pendingCount, expanded: router.expanded, hints: hints,
                cwd: request.cwd, since: hooks[request.id]?.arrival ?? pollerItems[request.id]?.created,
                queued: pendingItems.dropFirst().map(peek(for:)), docked: dock.docked, dockStyle: dockStyle
            )
        case let .attention(agent, prompt):
            let tracked = poller.agent(withID: agent.id)
            let isChat = tracked.map { !$0.isTerminal } ?? false
            let session = agent.orcaSessionId
            return PanelState(
                kind: .attention, provider: agent.provider.rawValue, workspace: agent.workspace ?? "",
                host: poller.hostName(for: tracked?.environment), title: agent.title, tool: "",
                summary: prompt, detail: pollerItems[agent.id]?.detail ?? prompt,
                count: pendingCount, expanded: router.expanded, hints: hints,
                cwd: tracked?.record.worktreePath ?? "", since: pollerItems[agent.id]?.created,
                queued: pendingItems.dropFirst().map(peek(for:)), docked: dock.docked, dockStyle: dockStyle,
                isChat: isChat, chatTranscript: isChat ? chatTranscripts[session] : nil,
                chatSending: isChat && sendingChats.contains(session),
                chatError: isChat ? chatErrors[session] : nil,
                isRequest: isChat && tracked.flatMap(pendingApproval(of:)) == prompt
            )
        }
    }

    private func peek(for item: Pending) -> PanelState.Peek {
        switch item {
        case let .permission(request):
            let env = agentFor(request)?.environment ?? environment(of: request)
            return .init(kind: .permission, provider: request.provider.rawValue,
                         host: poller.hostName(for: env), tool: request.tool, summary: request.summary)
        case let .attention(agent, prompt):
            return .init(kind: .attention, provider: agent.provider.rawValue,
                         host: poller.hostName(for: poller.agent(withID: agent.id)?.environment),
                         tool: "", summary: prompt)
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
