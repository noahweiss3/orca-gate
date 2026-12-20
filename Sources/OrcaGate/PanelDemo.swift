import AppKit
import GateCore

/// Hidden debug mode: `OrcaGate --demo-panel <scene> [--dark|--light]` shows the
/// panel with sample states in an in-memory queue, driven by the real Hotkeys and
/// KeyRouter. It never starts the hook server or the Orca poller and never installs
/// hooks. Approved or denied items leave the queue; an empty queue refills after 2 s.
/// Scenes: interactive (default), collapsed, expanded, stack, attention, attention-expanded,
/// terminal, long, long-expanded. Add --no-hotkeys for static screenshots.
@MainActor
final class PanelDemo {
    private var panel: PanelView!
    private var hotkeys: Hotkeys?
    private var queue = ApprovalQueue()
    private var router = KeyRouter(expanded: false)
    private var templates: [UUID: PanelState] = [:]
    private var lastCurrentID: UUID?
    private let scene: String
    private var timer: Timer?

    static func requestedScene() -> String? {
        let args = CommandLine.arguments
        guard let flag = args.firstIndex(of: "--demo-panel") else { return nil }
        if args.contains("--dark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
        if args.contains("--light") { NSApp.appearance = NSAppearance(named: .aqua) }
        let next = args.index(after: flag)
        return next < args.endIndex && !args[next].hasPrefix("--") ? args[next] : "interactive"
    }

    init(scene: String) {
        self.scene = scene
        panel = PanelView(
            onKey: { [weak self] key in self?.handle(key) },
            onClose: { [weak self] in self?.close() }
        )
        // Same Hotkeys + KeyRouter path the app uses, against an in-memory queue.
        // Static screenshot scenes pass --no-hotkeys so nothing global is grabbed.
        if !CommandLine.arguments.contains("--no-hotkeys") {
            hotkeys = Hotkeys { [weak self] key in self?.handle(key) }
        }
        fill()
        if scene.hasSuffix("-expanded") || scene == "expanded" || scene == "terminal" { router.expanded = true }
        refresh()
    }

    private func fill() {
        queue = ApprovalQueue()
        templates = [:]
        for state in Self.states(for: scene) {
            let id = UUID()
            var template = state
            template.since = Date()
            templates[id] = template
            switch state.kind {
            case .permission:
                queue.add(.permission(PermissionRequest(
                    id: id, provider: Provider(rawValue: state.provider) ?? .other, sessionID: id.uuidString,
                    cwd: state.cwd, tool: state.tool, summary: state.summary, detail: state.detail,
                    source: .hook(Provider(rawValue: state.provider) ?? .other)
                )))
            case .attention:
                queue.add(.attention(OrcaAgent(
                    id: id, orcaSessionId: id.uuidString, kind: "terminal",
                    provider: Provider(rawValue: state.provider) ?? .other, state: "waiting",
                    title: state.title, workspace: state.workspace
                ), prompt: state.summary))
            }
        }
    }

    private func handle(_ key: Key) {
        let action = router.route(key, queue: queue)
        Log.info("demo key \(key) -> \(action)")
        switch action {
        case let .approve(id), let .deny(id):
            queue.remove(id: id)
            refillIfEmpty()
        case let .dismiss(session):
            queue.removeAttention(sessionID: session)
            refillIfEmpty()
        case .next: queue.next()
        // Demo nicety: the down arrow toggles, so one key tries both states.
        case .expand: router.expanded.toggle()
        case .collapse: router.expanded = false
        case .openThread: Log.info("demo: would open the Orca thread")
        case .passThrough, .none: break
        }
        refresh()
    }

    /// The card's X: dismisses attention items, drops permissions (the app releases them).
    private func close() {
        guard let current = queue.current else { return }
        queue.remove(id: GateController.id(of: current))
        Log.info("demo close button")
        refillIfEmpty()
        refresh()
    }

    private func refillIfEmpty() {
        guard queue.current == nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.queue.current == nil else { return }
                self.fill()
                self.refresh()
            }
        }
    }

    private var items: [Pending] {
        var copy = queue
        var result: [Pending] = []
        for _ in 0..<(queue.permissionCount + queue.attentionCount) {
            guard let item = copy.current else { break }
            result.append(item)
            copy.next()
        }
        return result
    }

    private func refresh() {
        let current = queue.current
        let currentID = current.map(GateController.id(of:))
        if currentID != lastCurrentID {
            if lastCurrentID != nil { router.expanded = false }
            lastCurrentID = currentID
        }
        hotkeys?.register(router.registeredKeys(queue: queue))
        guard let current, let id = currentID, var state = templates[id] else {
            panel.hide()
            return
        }
        let pending = items
        state.count = pending.count
        state.expanded = router.expanded
        state.hints = Self.hints(state.kind, count: pending.count, expanded: router.expanded)
        state.queued = pending.dropFirst().compactMap { item in
            templates[GateController.id(of: item)].map {
                PanelState.Peek(kind: $0.kind, provider: $0.provider, host: $0.host, tool: $0.tool, summary: $0.summary)
            }
        }
        _ = current
        panel.show(state)
    }

    // MARK: Sample data

    private static func hints(_ kind: PanelState.Kind, count: Int, expanded: Bool) -> [PanelState.Hint] {
        var hints: [PanelState.Hint] = kind == .permission
            ? [.init(keys: "⌥↩", label: "Approve"), .init(keys: "⌥⌫", label: "Deny")]
            : [.init(keys: "⌥↩", label: "Open"), .init(keys: "⌥⌫", label: "Dismiss")]
        if count > 1 { hints.append(.init(keys: "⌥⇥", label: "Next")) }
        hints.append(expanded ? .init(keys: "⌥↑", label: "Less") : .init(keys: "⌥↓", label: "Details"))
        hints.append(.init(keys: "⌥O", label: "Open thread"))
        if expanded, kind == .permission { hints.append(.init(keys: "Esc", label: "Deny")) }
        return hints
    }

    private static let bash = PanelState(
        kind: .permission, provider: "claude", workspace: "acme-web", host: "local",
        title: "Fix flaky checkout test", tool: "Bash", summary: "npm test -- --watch=false",
        detail: "npm test -- --watch=false", count: 1, expanded: false,
        hints: hints(.permission, count: 1, expanded: false),
        cwd: NSHomeDirectory() + "/repos/acme-web", since: Date()
    )

    private static let patch = """
    *** Begin Patch
    *** Update File: src/middleware/rateLimit.ts
    @@ -18,9 +18,14 @@ export function rateLimit(opts: LimitOptions)
       const window = opts.windowMs ?? DEFAULT_WINDOW
    -  const key = req.ip
    +  const key = req.user?.id ?? req.ip
    +  const limit = req.user ? opts.authedMax : opts.anonMax
    +  if (limit === 0) return next()
       const hits = await store.incr(key, window)
    -  if (hits > opts.max) return res.status(429).end()
    +  if (hits > limit) return res.status(429).set('Retry-After', String(window / 1000)).end()
    *** Update File: test/rateLimit.test.ts
    @@ -12,3 +12,7 @@ describe('rateLimit', () => {
    +  it('uses the user id when signed in', async () => {
    +    expect(await hit(signedIn)).toBe(200)
    +  })
    *** End Patch
    """

    private static let codexPatch = PanelState(
        kind: .permission, provider: "codex", workspace: "notes-api", host: "build-box",
        title: "Add rate limits", tool: "apply_patch",
        summary: "apply_patch src/middleware/rateLimit.ts test/rateLimit.test.ts",
        detail: patch, count: 1, expanded: true, hints: hints(.permission, count: 1, expanded: true),
        cwd: "/srv/notes-api", since: Date().addingTimeInterval(-12)
    )

    private static let screen = """
    codex  ~/srv/notes-api (main)
    ● apply_patch
      src/middleware/rateLimit.ts   +5 -2
      test/rateLimit.test.ts        +3 -0

    Allow Codex to apply these changes?
    › 1. Yes, apply
      2. Yes, and don't ask again this session
      3. No, tell Codex what to do differently



    """

    private static let terminal = PanelState(
        kind: .permission, provider: "codex", workspace: "notes-api", host: "build-box",
        title: "Add rate limits", tool: "Terminal",
        summary: "Allow Codex to apply these changes?", detail: screen, count: 1, expanded: true,
        hints: hints(.permission, count: 1, expanded: true), cwd: "/srv/notes-api",
        since: Date().addingTimeInterval(-12)
    )

    private static let cursorWrite = PanelState(
        kind: .permission, provider: "cursor", workspace: "acme-web", host: "local",
        title: "Orders route pagination", tool: "Write", summary: "src/routes/orders.ts  +18 −4",
        detail: "src/routes/orders.ts\nOld string: 412 characters\nNew string: 980 characters",
        count: 3, expanded: false, hints: hints(.permission, count: 3, expanded: false),
        cwd: NSHomeDirectory() + "/repos/acme-web", since: Date(),
        queued: [
            .init(kind: .permission, provider: "codex", host: "staging", tool: "Bash", summary: "git push origin feat/rate-limits"),
            .init(kind: .attention, provider: "antigravity", host: "local", tool: "", summary: "Keep the old schema around?"),
        ]
    )

    private static let codexPush = PanelState(
        kind: .permission, provider: "codex", workspace: "notes-api", host: "staging",
        title: "Release branch", tool: "Bash", summary: "git push origin feat/rate-limits",
        detail: "git push origin feat/rate-limits", count: 1, expanded: false,
        hints: hints(.permission, count: 1, expanded: false), cwd: "/home/ubuntu/notes-api"
    )

    private static let question = PanelState(
        kind: .attention, provider: "antigravity", workspace: "notes-db", host: "staging",
        title: "Tags migration", tool: "",
        summary: "Should the migration backfill existing notes with the new tags, or apply them only to notes created after today?",
        detail: "Should the migration backfill existing notes with the new tags, or apply them only to notes created after today?\n\n  1. Backfill all notes\n  2. Only new notes\n\n> ",
        count: 1, expanded: false, hints: hints(.attention, count: 1, expanded: false),
        since: Date().addingTimeInterval(-125)
    )

    private static let longCommand = PanelState(
        kind: .permission, provider: "claude", workspace: "acme-mobile", host: "local",
        title: "Offline sync with a very long session title that keeps going", tool: "Bash",
        summary: "cd apps/mobile && pnpm exec detox test --configuration ios.sim.release --record-logs all --take-screenshots failing --headless --cleanup && rm -rf ./artifacts/tmp",
        detail: "cd apps/mobile && pnpm exec detox test --configuration ios.sim.release --record-logs all --take-screenshots failing --headless --cleanup && rm -rf ./artifacts/tmp",
        count: 1, expanded: false, hints: hints(.permission, count: 1, expanded: false),
        cwd: NSHomeDirectory() + "/repos/acme-mobile", since: Date().addingTimeInterval(-40)
    )

    private static func expandedCopy(_ state: PanelState) -> PanelState {
        var copy = state
        copy.expanded = true
        copy.hints = hints(state.kind, count: state.count, expanded: true)
        return copy
    }

    private static func states(for scene: String) -> [PanelState] {
        switch scene {
        case "collapsed": [bash]
        case "expanded": [codexPatch]
        case "terminal": [terminal]
        case "attention": [question]
        case "attention-expanded": [expandedCopy(question)]
        case "long": [longCommand]
        case "long-expanded": [expandedCopy(longCommand)]
        case "stack": [cursorWrite, codexPush, question]
        default: [bash, cursorWrite, codexPatch, question, terminal, longCommand]
        }
    }
}
