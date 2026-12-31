import AppKit
import GateCore

/// Corner toast stack: a Liquid Glass card in the top-right corner of the screen
/// with the mouse, the rest of the queue fanned behind it as slivers, and a key
/// hint strip underneath when more than one item is waiting. Docked, the stack
/// collapses into a small tab flush with the right screen edge (PanelDock.swift).
/// Neither window ever activates Orca Gate or takes keys; the global hotkeys do
/// the work, and buttons send the same commands the hotkeys would.
@MainActor
final class PanelView: GatePanel {
    private let panel = PanelView.makeWindow()
    private let tabPanel = PanelView.makeWindow()
    private let root = StyledView()
    private let tabRoot = StyledView()
    private let onCommand: (GateCommand) -> Void
    private let onClose: () -> Void
    private let onSendReply: (String) -> Void
    /// Demo screenshots only (`--demo-panel ... --backdrop`): paints a wallpaper inside
    /// each window behind the glass, so window captures show realistic glass even
    /// when the screen is locked. Never set by the app.
    var backdrop: (() -> NSView)?

    private var lastState: PanelState?
    private var card: ToastCard?
    private var dockTab: DockTab?
    private var screen: NSScreen?
    private var ticker: Timer?
    /// Bumped whenever a window starts showing or leaving, so a stale fade-out
    /// completion never orders out a window that has been shown again since.
    private var stackGeneration = 0
    private var tabGeneration = 0
    private var stackLeaving = false
    private var tabLeaving = false

    /// Transparent room around the stack so glass edges and shadows are not clipped.
    private let margin: CGFloat = 24
    /// Gap between the card and the screen's right edge and menu bar.
    private let inset = NSSize(width: 12, height: 10)

    /// `onCommand` receives the same commands the hotkeys send; `onClose` is the card's X.
    init(
        onCommand: @escaping (GateCommand) -> Void,
        onClose: @escaping () -> Void,
        onSendReply: @escaping (String) -> Void = { _ in }
    ) {
        self.onCommand = onCommand
        self.onClose = onClose
        self.onSendReply = onSendReply
        root.flipsY = true
        panel.contentView = root
        tabRoot.flipsY = true
        tabPanel.contentView = tabRoot
        // The tab draws its own layer shadow, which moves with it as it slides.
        tabPanel.hasShadow = false
    }

    private static func makeWindow() -> GateNSPanel {
        let window = GateNSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 160),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered, defer: true
        )
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.isFloatingPanel = true
        window.hidesOnDeactivate = false
        window.becomesKeyOnlyIfNeeded = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isMovable = false
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        return window
    }

    private var stackShown: Bool { panel.isVisible && !stackLeaving }
    private var tabShown: Bool { tabPanel.isVisible && !tabLeaving }
    private static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    // MARK: GatePanel

    func show(_ state: PanelState) {
        let visible = stackShown || tabShown
        // Refreshes arrive every poll; skip identical states so scroll and selection survive.
        guard state != lastState || !visible else { return }
        let previous = visible ? lastState : nil
        lastState = state
        if !visible { screen = Self.screenWithMouse() }
        if state.docked {
            showTab(state)
        } else {
            showStack(state, previous: previous)
        }
    }

    func hide() {
        lastState = nil
        startTicker(false)
        let reduceMotion = Self.reduceMotion
        dismissStack(offset: reduceMotion ? 0 : 16, duration: reduceMotion ? 0.12 : 0.2, toEdge: false)
        dismissTab()
    }

    func pulse() {
        guard tabShown else { return }
        dockTab?.pulse(reduceMotion: Self.reduceMotion)
    }

    // MARK: Stack

    private func showStack(_ state: PanelState, previous: PanelState?) {
        let fromTab = tabShown
        if fromTab { dismissTab() }

        panel.allowsKey = state.expanded
        if !state.expanded, panel.isKeyWindow {
            // Hand keyboard focus back to whatever the user was typing in.
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }

        let size = build(state)
        let frame = targetFrame(size: size)
        let reduceMotion = Self.reduceMotion

        if !stackShown {
            stackGeneration += 1
            let midExit = stackLeaving && panel.isVisible
            stackLeaving = false
            if !midExit {
                // Fresh: a short glide in. Undocking: a longer slide back out of the edge.
                let offset: CGFloat = reduceMotion ? 0 : (fromTab ? Self.edgeSlide(size.width) : 28)
                panel.alphaValue = 0
                panel.setFrame(frame.offsetBy(dx: offset, dy: 0), display: false)
            }
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = reduceMotion ? 0.15 : (fromTab ? 0.36 : 0.32)
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
                panel.animator().alphaValue = 1
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            panel.setFrame(frame, display: true)
            if let previous, !previous.docked, Self.contentChanged(previous, state) {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = reduceMotion ? 0.12 : 0.18
                fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
                root.layer?.add(fade, forKey: "content")
            }
        }
        startTicker(state.since != nil && state.count <= 1)
    }

    /// Fades the stack out, sliding it right: a nudge when hiding, a longer slide
    /// toward the edge when docking.
    private func dismissStack(offset: CGFloat, duration: TimeInterval, toEdge: Bool) {
        guard stackShown else { return }
        stackGeneration += 1
        let generation = stackGeneration
        stackLeaving = true
        panel.allowsKey = false
        if panel.isKeyWindow {
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            if toEdge { context.timingFunction = CAMediaTimingFunction(controlPoints: 0.45, 0, 0.85, 0.5) }
            panel.animator().alphaValue = 0
            if offset != 0 { panel.animator().setFrame(panel.frame.offsetBy(dx: offset, dy: 0), display: true) }
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.stackGeneration == generation else { return }
                self.stackLeaving = false
                self.panel.orderOut(nil)
                self.panel.alphaValue = 1
                self.root.subviews.forEach { $0.removeFromSuperview() }
                self.card = nil
            }
        })
    }

    // MARK: Dock tab

    private func showTab(_ state: PanelState) {
        let reduceMotion = Self.reduceMotion
        if stackShown {
            startTicker(false)
            dismissStack(offset: reduceMotion ? 0 : Self.edgeSlide(panel.frame.width),
                         duration: reduceMotion ? 0.12 : 0.24, toEdge: true)
        }
        let model = DockTab.Model(state)
        let entering = !tabShown
        if entering || dockTab?.model != model {
            tabRoot.subviews.forEach { $0.removeFromSuperview() }
            let tab = DockTab(model: model) { [onCommand] in onCommand(.undock) }
            addBackdrop(to: tabRoot, size: tab.size)
            tabRoot.addSubview(tab.view)
            dockTab = tab
        }
        guard let dockTab else { return }
        tabPanel.setFrame(tabFrame(size: dockTab.size), display: true)
        guard entering else { return }
        tabGeneration += 1
        tabLeaving = false
        tabPanel.orderFrontRegardless()
        if reduceMotion {
            tabPanel.alphaValue = 0
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15
                tabPanel.animator().alphaValue = 1
            }
        } else {
            tabPanel.alphaValue = 1
            dockTab.slide(in: true, duration: 0.34)
        }
    }

    /// Slides the tab back into the edge (or fades it with Reduce Motion), then orders it out.
    private func dismissTab() {
        guard tabShown, let dockTab else { return }
        tabGeneration += 1
        let generation = tabGeneration
        tabLeaving = true
        let finish: @Sendable @MainActor () -> Void = { [weak self] in
            guard let self, self.tabGeneration == generation else { return }
            self.tabLeaving = false
            self.tabPanel.orderOut(nil)
            self.tabPanel.alphaValue = 1
            self.tabRoot.subviews.forEach { $0.removeFromSuperview() }
            self.dockTab = nil
        }
        if Self.reduceMotion {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.12
                tabPanel.animator().alphaValue = 0
            }, completionHandler: {
                MainActor.assumeIsolated { finish() }
            })
        } else {
            dockTab.slide(in: false, duration: 0.2, completion: finish)
        }
    }

    // MARK: Layout

    /// Rebuilds the stack for `state` and returns the window size it needs.
    private func build(_ state: PanelState) -> NSSize {
        root.subviews.forEach { $0.removeFromSuperview() }
        let visibleHeight = (screen ?? NSScreen.main)?.visibleFrame.height ?? 800
        let maxBox = max(120, min(320, visibleHeight - 330))
        let onCommand = onCommand
        let card = ToastCard(
            state: state, maxBoxHeight: maxBox,
            onKey: { onCommand(.key($0)) }, onClose: onClose, onDock: { onCommand(.dock) },
            onSendReply: onSendReply
        )
        self.card = card

        let cardSize = card.view.fittingSize
        let peeks = state.queued.prefix(2).enumerated().map { index, peek in
            PeekFactory.make(peek, width: (cardSize.width * (index == 0 ? 0.94 : 0.87)).rounded()) {
                onCommand(.key(.optTab))
            }
        }
        let hints = state.count > 1 ? HintStrip.make(state.hints) : nil
        let hintSize = hints?.fittingSize ?? .zero
        let clear = state.count > 1 ? ClearAllButton.make(count: state.count) { onCommand(.clearAll) } : nil
        let clearSize = clear?.fittingSize ?? .zero
        let contentWidth = max(cardSize.width, hintSize.width, clearSize.width)

        // Card on top of the first sliver, which sits on top of the second.
        var y = margin + cardSize.height
        var placed: [(NSView, NSRect)] = []
        for peek in peeks {
            let size = peek.fittingSize
            let x = margin + contentWidth - cardSize.width + (cardSize.width - size.width) / 2
            let frame = NSRect(x: x, y: y - ToastLayout.peekTuck, width: size.width, height: size.height)
            placed.append((peek, frame))
            y = frame.maxY
        }
        addBackdrop(to: root, size: NSSize(width: contentWidth + margin * 2, height: 2000))
        for (view, frame) in placed.reversed() { place(view, frame) }
        place(card.view, NSRect(x: margin + contentWidth - cardSize.width, y: margin, width: cardSize.width, height: cardSize.height))
        if let hints {
            y += 10
            place(hints, NSRect(x: margin + contentWidth - hintSize.width, y: y, width: hintSize.width, height: hintSize.height))
            y += hintSize.height
        }
        if let clear {
            y += 6
            place(clear, NSRect(x: margin + contentWidth - clearSize.width, y: y, width: clearSize.width, height: clearSize.height))
            y += clearSize.height
        }
        panel.invalidateShadow()
        return NSSize(width: contentWidth + margin * 2, height: y + margin)
    }

    private func addBackdrop(to parent: NSView, size: NSSize) {
        guard let backdrop else { return }
        let view = backdrop()
        view.frame = NSRect(origin: .zero, size: size)
        parent.addSubview(view)
    }

    private func place(_ view: NSView, _ frame: NSRect) {
        view.translatesAutoresizingMaskIntoConstraints = true
        view.frame = frame.integral
        root.addSubview(view)
    }

    private var visibleFrame: NSRect {
        let screen = screen ?? NSScreen.main ?? NSScreen.screens.first
        return screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    private func targetFrame(size: NSSize) -> NSRect {
        let visible = visibleFrame
        return NSRect(
            x: visible.maxX - size.width + margin - inset.width,
            y: visible.maxY - size.height + margin - inset.height,
            width: size.width, height: size.height
        )
    }

    /// The tab's window ends exactly at the screen edge; the tab's top lines up with
    /// where the card's top was.
    private func tabFrame(size: NSSize) -> NSRect {
        let visible = visibleFrame
        let top = visible.maxY - inset.height + DockTab.topRoom
        return NSRect(x: visible.maxX - size.width, y: top - size.height, width: size.width, height: size.height)
    }

    /// How far the stack slides toward the edge when docking or undocking. Kept
    /// short so the window never crosses most of the way onto a display to the right.
    private static func edgeSlide(_ width: CGFloat) -> CGFloat {
        min(160, width * 0.4)
    }

    private static func screenWithMouse() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    }

    private static func contentChanged(_ a: PanelState, _ b: PanelState) -> Bool {
        a.expanded != b.expanded || a.summary != b.summary || a.provider != b.provider || a.kind != b.kind
            || a.isChat != b.isChat || a.chatTranscript != b.chatTranscript
            || a.chatSending != b.chatSending || a.chatError != b.chatError || a.isRequest != b.isRequest
    }

    // MARK: Age label

    private func startTicker(_ on: Bool) {
        ticker?.invalidate()
        ticker = nil
        guard on else { return }
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let label = self.card?.timeLabel else { return }
                label.stringValue = ProviderInfo.age(since: self.lastState?.since)
            }
        }
    }
}

/// Never takes key focus while collapsed, so showing it does not steal keystrokes.
/// Expanded, it may become key only when the user clicks into the request text,
/// which lets them select and copy it.
final class GateNSPanel: NSPanel {
    var allowsKey = false
    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }
}
