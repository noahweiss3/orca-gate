import AppKit
import GateCore

/// Hidden debug mode: `OrcaGate --demo-panel <scene> [--dark|--light]` shows the
/// panel with sample states in an in-memory queue, driven by the real Hotkeys and
/// KeyRouter. It never starts the hook server or the Orca poller and never installs
/// hooks. Approved, denied or cleared items leave the queue; an empty queue refills
/// after 2 s. Option-Right docks, Option-Left undocks, Option-Shift-Delete clears all.
/// Scenes: interactive (default), collapsed, expanded, stack, attention, attention-expanded,
/// terminal, long, long-expanded, docked-a, docked-b, docked-c, docked-d (the stack,
/// docked with that tab style), arrivals (a new request every 4 s, to try the
/// arrival setting while docked), tour (hands free: docks, receives two requests,
/// undocks, clears all, repeats). Flags: --no-hotkeys for static screenshots,
/// --docked to start docked, --tab a|b|c|d for the tab style, --stay-docked or
/// --expand-on-arrival to override the arrival setting, and --backdrop to paint a
/// wallpaper behind the glass inside the windows (for window captures while the
/// screen is locked).
@MainActor
final class PanelDemo {
    private var panel: PanelView!
    private var hotkeys: Hotkeys?
    private var queue = ApprovalQueue()
    private var router = KeyRouter(expanded: false)
    private var dock = DockState(arrival: GateSettings.arrivalBehavior)
    private var dockStyle = GateSettings.dockStyle
    private var templates: [UUID: PanelState] = [:]
    private var lastCurrentID: UUID?
    private let scene: String
    private var timer: Timer?
    private var arrivals = 0
    private var tourStep = 0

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
            onCommand: { [weak self] command in self?.handle(command) },
            onClose: { [weak self] in self?.close() },
            onSendReply: { text in Log.info("demo: would send inline reply: \(text)") }
        )
        if CommandLine.arguments.contains("--backdrop") {
            panel.backdrop = { DemoBackdrop() }
        }
        // Same Hotkeys + KeyRouter path the app uses, against an in-memory queue.
        // Static screenshot scenes pass --no-hotkeys so nothing global is grabbed.
        if !CommandLine.arguments.contains("--no-hotkeys") {
            hotkeys = Hotkeys { [weak self] command in self?.handle(command) }
        }
        let args = CommandLine.arguments
        if let flag = args.firstIndex(of: "--tab"), flag + 1 < args.endIndex,
           let style = DockStyle.allCases.first(where: { $0.letter.lowercased() == args[flag + 1].lowercased() }) {
            dockStyle = style
        }
        if args.contains("--stay-docked") || scene == "tour" { dock.arrival = .stayDocked }
        if args.contains("--expand-on-arrival") { dock.arrival = .expand }
        if scene != "hero" { fill() }
        if scene.hasSuffix("-expanded") || scene == "expanded" || scene == "terminal" { router.expanded = true }
        let dockedStyle = Self.dockedStyle(for: scene)
        if let dockedStyle { dockStyle = dockedStyle }
        if dockedStyle != nil || args.contains("--docked") {
            dock.sync(pending: Set(items.map(GateController.id(of:))))
            dock.dock()
        }
        switch scene {
        case "arrivals":
            timer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.arrive() }
            }
        case "tour":
            timer = Timer.scheduledTimer(withTimeInterval: 1.8, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tour() }
            }
        case "hero": playHero()
        default: break
        }
        refresh()
    }

    // MARK: Hero recording

    private var stage: DemoStage?

    /// The README animation (scripts/record-hero.sh): one scripted run over a fake
    /// desktop, then quit. `--record <folder>` saves a still of every step.
    private func playHero() {
        dock.arrival = .stayDocked
        dockStyle = .tile
        let stage = DemoStage()
        self.stage = stage
        let args = CommandLine.arguments
        if let flag = args.firstIndex(of: "--record"), flag + 1 < args.endIndex {
            stage.record(to: URL(fileURLWithPath: args[flag + 1]))
        }
        panel.backdrop = { stage.windowBackdrop() }
        let steps: [(caption: String, action: () -> Void)] = [
            ("", {}),
            ("", { [self] in add(Self.heroClaude) }),
            ("", { [self] in add(Self.codexPush) }),
            ("", { [self] in add(Self.question) }),
            ("⌥↩  Allow", { [self] in handle(.key(.optReturn)) }),
            ("⌥⌫  Deny", { [self] in handle(.key(.optDelete)) }),
            ("⌥→  Dock to the side", { [self] in handle(.dock) }),
            ("A new request arrives", { [self] in add(Self.cursorWrite) }),
            ("⌥←  Bring back", { [self] in handle(.undock) }),
            ("⌥⇧⌫  Clear all", { [self] in handle(.clearAll) }),
        ]
        playHero(steps[...], on: stage)
    }

    /// One step at a time: act, let the animation settle, take the still, go on.
    private func playHero(_ steps: ArraySlice<(caption: String, action: () -> Void)>, on stage: DemoStage) {
        guard let step = steps.first else { exit(0) }
        stage.caption = step.caption
        step.action()
        refresh()
        takeStill(on: stage, tries: 12) { [self] in playHero(steps.dropFirst(), on: stage) }
    }

    /// Animations can lag, so try again until the still shows what the queue holds.
    private func takeStill(on stage: DemoStage, tries: Int, then next: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [self] in
            MainActor.assumeIsolated {
                if stage.snapshot(showsPanel: queue.current != nil) || tries <= 1 {
                    next()
                } else {
                    takeStill(on: stage, tries: tries - 1, then: next)
                }
            }
        }
    }

    private static let heroClaude = PanelState(
        kind: .permission, provider: "claude", workspace: "acme-web", host: "local",
        title: "Fix the checkout tests", tool: "Bash", summary: "npm test -- --watch=false",
        detail: "npm test -- --watch=false", count: 1, expanded: false,
        hints: hints(.permission, count: 1, expanded: false),
        cwd: NSHomeDirectory() + "/repos/acme-web", since: Date()
    )

    /// The tour scene: one step every 1.8 s, then around again after the refill.
    private func tour() {
        let steps: [GateCommand?] = [.dock, nil, nil, .undock, .clearAll, nil, nil]
        let step = tourStep % steps.count
        tourStep += 1
        if step == 1 || step == 2 {
            arrive()
        } else if let command = steps[step] {
            handle(command)
        }
    }

    private func fill() {
        queue = ApprovalQueue()
        templates = [:]
        for state in Self.states(for: scene) { add(state) }
    }

    private func add(_ state: PanelState) {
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

    /// The arrivals scene: one more sample request every few seconds, up to six.
    private func arrive() {
        guard queue.permissionCount + queue.attentionCount < 6 else { return }
        let samples = [Self.codexPush, Self.question, Self.cursorWrite, Self.codexPatch, Self.longCommand]
        var next = samples[arrivals % samples.count]
        next.queued = []
        arrivals += 1
        add(next)
        Log.info("demo: new request arrived (\(next.provider) \(next.tool))")
        refresh()
    }

    private func handle(_ command: GateCommand) {
        switch command {
        case let .key(key):
            // Like the app: never act on cards that are docked out of sight.
            guard !dock.docked else { return }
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
            case .expand: router.expanded = true
            case .collapse: router.expanded = false
            case let .openThread(session):
                Log.info("demo: would open the Orca thread")
                queue.removeAttention(sessionID: session)
                refillIfEmpty()
            case .passThrough, .none: break
            }
        case .clearAll:
            guard !dock.docked, queue.current != nil else { return }
            Log.info("demo: clear all \(items.count) (nothing approved or denied)")
            queue = ApprovalQueue()
            refillIfEmpty()
        case .dock:
            if dock.dock() { Log.info("demo: docked") }
        case .undock:
            if dock.undock() { Log.info("demo: undocked") }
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
        let pending = items
        let change = dock.sync(pending: Set(pending.map(GateController.id(of:))))
        if change == .undockedForArrival { Log.info("demo: new request undocked the panel") }
        // Same rule as the app: docked, only Option-Left is live.
        if pending.isEmpty {
            hotkeys?.register([])
        } else if dock.docked {
            hotkeys?.register([.undock])
        } else {
            let keys = dock.allowedKeys(router.registeredKeys(queue: queue))
            hotkeys?.register(Set(keys.map(GateCommand.key)).union([.clearAll, .dock]))
        }
        guard let id = currentID, var state = templates[id] else {
            panel.hide()
            return
        }
        state.count = pending.count
        state.expanded = router.expanded
        state.hints = Self.hints(state.kind, count: pending.count, expanded: router.expanded)
        state.queued = pending.dropFirst().compactMap { item in
            templates[GateController.id(of: item)].map {
                PanelState.Peek(kind: $0.kind, provider: $0.provider, host: $0.host, tool: $0.tool, summary: $0.summary)
            }
        }
        state.docked = dock.docked
        state.dockStyle = dockStyle
        panel.show(state)
        if change == .arrivedWhileDocked { panel.pulse() }
    }

    private static func dockedStyle(for scene: String) -> DockStyle? {
        switch scene {
        case "docked-a": .pill
        case "docked-b": .bump
        case "docked-c": .tile
        case "docked-d": .strip
        default: nil
        }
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
        case "stack", "docked-a", "docked-b", "docked-c", "docked-d": [cursorWrite, codexPush, question]
        case "arrivals": [bash]
        case "tour": [cursorWrite, codexPush]
        default: [bash, cursorWrite, codexPatch, question, terminal, longCommand]
        }
    }
}

/// A wallpaper painted inside the demo windows for `--backdrop` screenshots, so the
/// glass has something to refract. Top-anchored, since the windows grow downward.
final class DemoBackdrop: NSView {
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let colors: [NSColor] = dark
            ? [Palette.hex(0x0D1A4D), Palette.hex(0x38246B), Palette.hex(0x14506F)]
            : [Palette.hex(0x9EC7FA), Palette.hex(0xEDCCE6), Palette.hex(0xFCEDCC)]
        NSGradient(colors: colors)?.draw(in: bounds, angle: 35)
        // Soft shapes, offset from the right edge like windows and icons on a desktop.
        NSColor.white.withAlphaComponent(dark ? 0.1 : 0.5).setFill()
        NSBezierPath(roundedRect: NSRect(x: -30, y: 70, width: bounds.width * 0.62, height: 210), xRadius: 14, yRadius: 14).fill()
        Palette.hex(0xFF9A4D, dark ? 0.3 : 0.4).setFill()
        NSBezierPath(ovalIn: NSRect(x: bounds.width - 70, y: 150, width: 150, height: 150)).fill()
        Palette.hex(0x4DD6C2, dark ? 0.25 : 0.35).setFill()
        NSBezierPath(ovalIn: NSRect(x: bounds.width * 0.3, y: 330, width: 120, height: 120)).fill()
    }
}
