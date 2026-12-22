import AppKit

// The docked state: the whole stack collapses to a small glass tab flush with the
// right screen edge. Four designs (DockStyle) so they can be compared in the app.
// Each shows the Orca Gate mark, a left chevron (click to bring the stack back) and
// the pending count. The tab's window never moves; its content slides in and out
// of the screen edge and is clipped by the window, so nothing spills onto a
// display to the right.

/// Orca Gate's mark: the shield and check from the approved mockup (16 unit
/// viewBox), white on an indigo tile, or alone in ink color.
final class GateGlyph: NSView {
    private let tiled: Bool
    private let radius: CGFloat
    private let markSize: CGFloat

    init(size: CGFloat, tiled: Bool = true) {
        self.tiled = tiled
        radius = (size * 0.27).rounded()
        markSize = tiled ? (size * 0.7).rounded() : size
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        if tiled {
            wantsLayer = true
            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOpacity = 0.16
            layer?.shadowRadius = 1.5
            layer?.shadowOffset = CGSize(width: 0, height: -1)
            layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        if tiled {
            let tile = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
            NSGradient(starting: Palette.hex(0x7383FF), ending: Palette.hex(0x4536D6))?.draw(in: tile, angle: -70)
            NSColor.white.withAlphaComponent(0.22).setStroke()
            let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: radius, yRadius: radius)
            edge.lineWidth = 0.5
            edge.stroke()
        }
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        let origin = (bounds.width - markSize) / 2
        context.translateBy(x: origin, y: origin + (tiled ? 0.3 : 0))
        context.scaleBy(x: markSize / 16, y: markSize / 16)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let ink = tiled ? NSColor.white : Palette.ink
            let p = { (x: CGFloat, y: CGFloat) in CGPoint(x: x, y: y) }
            let shield = NSBezierPath()
            shield.move(to: p(8, 1.8))
            shield.line(to: p(13, 3.8))
            shield.line(to: p(13, 7.9))
            shield.curve(to: p(8, 14.2), controlPoint1: p(13, 10.9), controlPoint2: p(10.9, 13.3))
            shield.curve(to: p(3, 7.9), controlPoint1: p(5.1, 13.3), controlPoint2: p(3, 10.9))
            shield.line(to: p(3, 3.8))
            shield.close()
            ink.withAlphaComponent(tiled ? 0.2 : 0.12).setFill()
            shield.fill()
            ink.setStroke()
            shield.lineWidth = 1.45
            shield.lineJoinStyle = .round
            shield.stroke()
            let check = NSBezierPath()
            check.move(to: p(5.7, 8.1))
            check.line(to: p(7.3, 9.7))
            check.line(to: p(10.3, 6.5))
            check.lineWidth = 1.5
            check.lineCapStyle = .round
            check.lineJoinStyle = .round
            check.stroke()
        }
        context.restoreGState()
    }
}

/// The small tab drawn while docked. Built from a `Model`; the panel rebuilds it
/// only when the model changes, so a pulse animation is not cut short by a poll.
@MainActor
final class DockTab {
    struct Model: Equatable {
        var style: DockStyle
        var count: Int
        /// Any permission waiting: red badge. Only questions and waiting agents: purple.
        var urgent: Bool
        /// Distinct providers in queue order, for the agent strip.
        var providers: [String]

        init(style: DockStyle, count: Int, urgent: Bool, providers: [String]) {
            self.style = style
            self.count = count
            self.urgent = urgent
            self.providers = providers
        }

        init(_ state: PanelState) {
            var seen: Set<String> = []
            let all = [state.provider] + state.queued.map(\.provider)
            self.init(style: state.dockStyle, count: state.count, urgent: state.hasPermission,
                      providers: all.filter { seen.insert($0).inserted })
        }
    }

    /// Transparent room around the tab inside its window, for the shadow, a badge
    /// that overflows the glass, and the hover and pulse nudges.
    /// The top room matches the stack's margin, so both windows get the same
    /// treatment under the menu bar and the tab's top lands where the card's top was.
    private static let room = NSEdgeInsets(top: 24, left: 26, bottom: 26, right: 0)
    /// Distance from the window's top to the tab's top.
    static var topRoom: CGFloat { room.top }

    let model: Model
    /// Window content: flipped, `size` big, tab flush with its right edge.
    let view = StyledView()
    let size: NSSize
    /// Visible tab size, excluding the glass hidden past the screen edge.
    let tabSize: NSSize

    private let slider = StyledView()
    private let badge: StyledView
    private let chevron: NSImageView
    private let restX: CGFloat
    private var hovering = false

    init(model: Model, onClick: @escaping () -> Void) {
        let room = Self.room
        let glyphs = Array(model.providers.prefix(3))
        let badge = Self.makeBadge(model.count, urgent: model.urgent, ringed: model.style == .bump || model.style == .tile)
        // Agent strip: chevron, mark, divider, provider glyphs, badge.
        let glyphSize: CGFloat = 16
        let glyphStep = glyphSize + 4
        let glyphsWidth = glyphs.isEmpty ? 0 : glyphSize + glyphStep * CGFloat(glyphs.count - 1)
        let stripBadgeX: CGFloat = glyphs.isEmpty ? 54 : 63 + glyphsWidth + 9
        let tab: NSSize = switch model.style {
        case .pill: NSSize(width: 36, height: 98)
        case .bump: NSSize(width: 38, height: 76)
        case .tile: NSSize(width: 56, height: 56)
        case .strip: NSSize(width: stripBadgeX + badge.frame.width + 12, height: 36)
        }
        self.model = model
        self.badge = badge
        chevron = Self.makeChevron(size: model.style == .bump ? 8 : 9)
        tabSize = tab
        size = NSSize(width: room.left + tab.width, height: room.top + tab.height + room.bottom)
        restX = room.left

        view.flipsY = true
        view.frame = NSRect(origin: .zero, size: size)
        slider.flipsY = true

        // Glass wider than the tab: the part past the screen edge hides the right
        // corners and leaves room to nudge left without showing a gap.
        let radius: CGFloat = switch model.style {
        case .pill, .strip: 18
        case .bump: tab.height / 2
        case .tile: 15
        }
        let overhang = model.style == .bump ? tab.height / 2 : radius + 14
        let glassFrame = NSRect(x: 0, y: room.top, width: tab.width + overhang, height: tab.height)
        slider.frame = NSRect(x: restX, y: 0, width: glassFrame.width, height: size.height)
        let glass = makeGlass(content: NSView(), cornerRadius: radius, tint: Palette.glassTint)
        glass.translatesAutoresizingMaskIntoConstraints = true
        glass.frame = glassFrame
        slider.addSubview(glass)
        slider.style = { layer in
            layer.shadowColor = NSColor.black.cgColor
            layer.shadowOpacity = 0.2
            layer.shadowRadius = 8
            layer.shadowOffset = CGSize(width: 0, height: -3)
            layer.shadowPath = CGPath(roundedRect: glassFrame, cornerWidth: radius, cornerHeight: radius, transform: nil)
        }
        view.addSubview(slider)

        // Content positions are in tab coordinates: x from the tab's left edge, y from its top.
        let slider = slider
        func put(_ child: NSView, centerX: CGFloat, centerY: CGFloat, size childSize: NSSize? = nil) {
            let childSize = childSize ?? child.frame.size
            child.translatesAutoresizingMaskIntoConstraints = true
            child.frame = NSRect(x: centerX - childSize.width / 2, y: room.top + centerY - childSize.height / 2,
                                 width: childSize.width, height: childSize.height).integral
            slider.addSubview(child)
        }
        let chevronSize = chevron.fittingSize
        switch model.style {
        case .pill:
            put(GateGlyph(size: 24), centerX: 18, centerY: 22)
            put(chevron, centerX: 17.5, centerY: 49, size: chevronSize)
            put(badge, centerX: 18, centerY: 75)
        case .bump:
            put(GateGlyph(size: 22), centerX: 24, centerY: 38)
            put(chevron, centerX: 8, centerY: 38, size: chevronSize)
            put(badge, centerX: 12.5, centerY: 12.5)
        case .tile:
            put(chevron, centerX: 9, centerY: 28, size: chevronSize)
            put(GateGlyph(size: 28), centerX: 31, centerY: 28)
            put(badge, centerX: 43, centerY: 15)
        case .strip:
            put(chevron, centerX: 14, centerY: 18, size: chevronSize)
            put(GateGlyph(size: 22), centerX: 34, centerY: 18)
            if !glyphs.isEmpty {
                let divider = StyledView { $0.backgroundColor = Palette.hairline.cgColor }
                put(divider, centerX: 54, centerY: 18, size: NSSize(width: 1, height: 16))
                for (index, provider) in glyphs.enumerated() {
                    let glyph = ProviderGlyph(provider: provider, size: glyphSize, markSize: 10.5, radius: 4.5)
                    glyph.toolTip = ProviderInfo.name(provider)
                    put(glyph, centerX: 63 + glyphSize / 2 + glyphStep * CGFloat(index), centerY: 18)
                }
            }
            put(badge, centerX: stripBadgeX + badge.frame.width / 2, centerY: 18)
        }

        let hit = TabHitArea(frame: NSRect(x: room.left, y: room.top, width: tab.width, height: tab.height))
        hit.onClick = onClick
        hit.onHover = { [weak self] inside in self?.hover(inside) }
        let noun = model.count == 1 ? "request" : "requests"
        hit.toolTip = "\(model.count) \(noun) waiting. Click or press ⌥← to show."
        hit.setAccessibilityLabel("Orca Gate, \(model.count) \(noun) waiting. Show panel")
        view.addSubview(hit)
    }

    // MARK: Motion

    /// Slides the tab out of the screen edge (or back into it). The window clips it.
    func slide(in entering: Bool, duration: TimeInterval, completion: (@Sendable @MainActor () -> Void)? = nil) {
        let hidden = restX + tabSize.width + 14
        if entering { slider.setFrameOrigin(NSPoint(x: hidden, y: 0)) }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = entering
                ? CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
                : CAMediaTimingFunction(controlPoints: 0.4, 0, 0.9, 0.6)
            slider.animator().setFrameOrigin(NSPoint(x: entering ? restX - (hovering ? 3 : 0) : hidden, y: 0))
        }, completionHandler: {
            MainActor.assumeIsolated { completion?() }
        })
    }

    /// One-shot nudge for a request that arrived while docked: the tab pops out a
    /// little and the badge bounces. With Reduce Motion the badge only blinks.
    func pulse(reduceMotion: Bool) {
        guard let layer = badge.layer else { return }
        if reduceMotion {
            let blink = CAKeyframeAnimation(keyPath: "opacity")
            blink.values = [1, 0.3, 1, 0.3, 1]
            blink.keyTimes = [0, 0.25, 0.5, 0.75, 1]
            blink.duration = 0.9
            layer.add(blink, forKey: "pulse")
            return
        }
        let bounds = badge.bounds
        let center = CGPoint(x: bounds.width * (0.5 - layer.anchorPoint.x), y: bounds.height * (0.5 - layer.anchorPoint.y))
        func scaled(_ scale: CGFloat) -> NSValue {
            var transform = CATransform3DMakeTranslation(center.x, center.y, 0)
            transform = CATransform3DScale(transform, scale, scale, 1)
            transform = CATransform3DTranslate(transform, -center.x, -center.y, 0)
            return NSValue(caTransform3D: transform)
        }
        let bounce = CAKeyframeAnimation(keyPath: "transform")
        bounce.values = [scaled(1), scaled(1.38), scaled(0.9), scaled(1.08), scaled(1)]
        bounce.keyTimes = [0, 0.3, 0.55, 0.78, 1]
        bounce.duration = 0.62
        bounce.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 4)
        layer.add(bounce, forKey: "pulse")

        let out = restX - 10
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            slider.animator().setFrameOrigin(NSPoint(x: out, y: 0))
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.42
                    context.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 1.5, 0.5, 1)
                    self.slider.animator().setFrameOrigin(NSPoint(x: self.restX - (self.hovering ? 3 : 0), y: 0))
                }
            }
        })
    }

    private func hover(_ inside: Bool) {
        hovering = inside
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        chevron.contentTintColor = inside ? Palette.ink : Palette.ink2
        guard !reduceMotion else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
            slider.animator().setFrameOrigin(NSPoint(x: restX - (inside ? 3 : 0), y: 0))
        }
    }

    // MARK: Pieces

    private static func makeChevron(size: CGFloat) -> NSImageView {
        let image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .bold))
        let view = NSImageView(image: image ?? NSImage())
        view.contentTintColor = Palette.ink2
        return view
    }

    /// Count capsule: red when a permission waits, purple for questions only.
    private static func makeBadge(_ count: Int, urgent: Bool, ringed: Bool) -> StyledView {
        let text = count > 99 ? "99+" : "\(count)"
        let height: CGFloat = 18
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold)
        let label = makeLabel(text, font: font, color: .white)
        label.alignment = .center
        let textWidth = (text as NSString).size(withAttributes: [.font: font]).width
        let width = max(height, ceil(textWidth) + 10)
        let badge = StyledView { layer in
            layer.cornerRadius = height / 2
            layer.backgroundColor = (urgent ? Palette.badgeUrgent : Palette.badgeCalm).cgColor
            layer.borderWidth = ringed ? 1.5 : 0
            layer.borderColor = Palette.badgeRing.cgColor
        }
        badge.frame = NSRect(x: 0, y: 0, width: width, height: height)
        label.translatesAutoresizingMaskIntoConstraints = true
        label.frame = NSRect(x: 0, y: (height - label.fittingSize.height) / 2 + 0.5, width: width, height: label.fittingSize.height)
        badge.addSubview(label)
        return badge
    }
}

/// Click and hover target over the visible tab. Never takes focus.
private final class TabHitArea: NSView {
    var onClick: (() -> Void)?
    var onHover: ((Bool) -> Void)?
    private var pressed = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    override func mouseDown(with event: NSEvent) { pressed = true }
    override func mouseUp(with event: NSEvent) {
        defer { pressed = false }
        if pressed, bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }
}
