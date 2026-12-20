import AppKit
import GateCore

/// Corner toast stack: a Liquid Glass card in the top-right corner of the screen
/// with the mouse, the rest of the queue fanned behind it as slivers, and a key
/// hint strip underneath when more than one item is waiting. The panel never
/// activates Orca Gate and never takes keys; the global hotkeys do the work.
/// Buttons send the same `Key` the hotkeys would.
@MainActor
final class PanelView: GatePanel {
    private let panel: GateNSPanel
    private let root = StyledView()
    private let onKey: (Key) -> Void
    private let onClose: () -> Void

    private var lastState: PanelState?
    private var card: ToastCard?
    private var screen: NSScreen?
    private var ticker: Timer?
    private var hiding = false

    /// Transparent room around the stack so glass edges and shadows are not clipped.
    private let margin: CGFloat = 24
    /// Gap between the card and the screen's right edge and menu bar.
    private let inset = NSSize(width: 12, height: 10)

    /// `onKey` receives the same keys the hotkeys send; `onClose` is the card's X.
    init(onKey: @escaping (Key) -> Void, onClose: @escaping () -> Void) {
        self.onKey = onKey
        self.onClose = onClose
        panel = GateNSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 160),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered, defer: true
        )
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        root.flipsY = true
        panel.contentView = root
    }

    // MARK: GatePanel

    func show(_ state: PanelState) {
        // Refreshes arrive every poll; skip identical states so scroll and selection survive.
        guard state != lastState || !panel.isVisible || hiding else { return }
        let previous = hiding ? nil : lastState
        let appearing = !panel.isVisible || hiding
        hiding = false
        lastState = state
        if appearing { screen = Self.screenWithMouse() }

        panel.allowsKey = state.expanded
        if !state.expanded, panel.isKeyWindow {
            // Hand keyboard focus back to whatever the user was typing in.
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }

        let size = build(state)
        let frame = targetFrame(size: size)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        if appearing {
            panel.alphaValue = 0
            panel.setFrame(reduceMotion ? frame : frame.offsetBy(dx: 28, dy: 0), display: false)
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = reduceMotion ? 0.15 : 0.32
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
                panel.animator().alphaValue = 1
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            panel.setFrame(frame, display: true)
            if let previous, Self.contentChanged(previous, state) {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = reduceMotion ? 0.12 : 0.18
                fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
                root.layer?.add(fade, forKey: "content")
            }
        }
        startTicker(state.since != nil && state.count <= 1)
    }

    func hide() {
        guard panel.isVisible, !hiding else {
            lastState = nil
            return
        }
        hiding = true
        lastState = nil
        startTicker(false)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = reduceMotion ? 0.12 : 0.2
            panel.animator().alphaValue = 0
            if !reduceMotion { panel.animator().setFrame(panel.frame.offsetBy(dx: 16, dy: 0), display: true) }
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.hiding else { return }
                self.hiding = false
                self.panel.orderOut(nil)
                self.panel.alphaValue = 1
                self.root.subviews.forEach { $0.removeFromSuperview() }
                self.card = nil
                self.screen = nil
            }
        })
    }

    // MARK: Layout

    /// Rebuilds the stack for `state` and returns the window size it needs.
    private func build(_ state: PanelState) -> NSSize {
        root.subviews.forEach { $0.removeFromSuperview() }
        let visibleHeight = (screen ?? NSScreen.main)?.visibleFrame.height ?? 800
        let maxBox = max(120, min(320, visibleHeight - 330))
        let card = ToastCard(state: state, maxBoxHeight: maxBox, onKey: onKey, onClose: onClose)
        self.card = card

        let cardSize = card.view.fittingSize
        let peeks = state.queued.prefix(2).enumerated().map { index, peek in
            PeekFactory.make(peek, width: (cardSize.width * (index == 0 ? 0.94 : 0.87)).rounded()) { [onKey] in
                onKey(.optTab)
            }
        }
        let hints = state.count > 1 ? HintStrip.make(state.hints) : nil
        let hintSize = hints?.fittingSize ?? .zero
        let contentWidth = max(cardSize.width, hintSize.width)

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
        for (view, frame) in placed.reversed() { place(view, frame) }
        place(card.view, NSRect(x: margin + contentWidth - cardSize.width, y: margin, width: cardSize.width, height: cardSize.height))
        if let hints {
            y += 10
            place(hints, NSRect(x: margin + contentWidth - hintSize.width, y: y, width: hintSize.width, height: hintSize.height))
            y += hintSize.height
        }
        panel.invalidateShadow()
        return NSSize(width: contentWidth + margin * 2, height: y + margin)
    }

    private func place(_ view: NSView, _ frame: NSRect) {
        view.translatesAutoresizingMaskIntoConstraints = true
        view.frame = frame.integral
        root.addSubview(view)
    }

    private func targetFrame(size: NSSize) -> NSRect {
        let screen = screen ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSRect(
            x: visible.maxX - size.width + margin - inset.width,
            y: visible.maxY - size.height + margin - inset.height,
            width: size.width, height: size.height
        )
    }

    private static func screenWithMouse() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    }

    private static func contentChanged(_ a: PanelState, _ b: PanelState) -> Bool {
        a.expanded != b.expanded || a.summary != b.summary || a.provider != b.provider || a.kind != b.kind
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
