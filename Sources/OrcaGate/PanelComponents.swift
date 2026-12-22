import AppKit

// Building blocks for the corner toast: palette, glass, key chips, buttons and
// provider glyphs. Colors resolve per appearance so light and dark both work.

enum Palette {
    static func dynamic(_ light: NSColor, _ dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        }
    }

    private static func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha
        )
    }

    static func hex(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor { rgb(hex, alpha) }

    static let ink = dynamic(rgb(0x1D1D1F), rgb(0xF5F5F7))
    static let ink2 = dynamic(rgb(0x1D1D1F, 0.62), rgb(0xF5F5F7, 0.66))
    static let ink3 = dynamic(rgb(0x1D1D1F, 0.42), rgb(0xF5F5F7, 0.42))
    static let remote = dynamic(rgb(0x0E8A7A), rgb(0x4FD6C2))
    static let remoteFill = dynamic(rgb(0x0E8A7A, 0.12), rgb(0x2FC1AC, 0.18))
    static let localFill = dynamic(rgb(0x000000, 0.05), rgb(0xFFFFFF, 0.09))
    static let need = dynamic(rgb(0x6A4CF0), rgb(0xA996FF))
    static let needText = dynamic(rgb(0x4A2FD0), rgb(0xC2B6FF))
    static let needFill = dynamic(rgb(0x6A4CF0, 0.12), rgb(0x8B73FF, 0.24))
    static let needHalo = dynamic(rgb(0x6A4CF0, 0.16), rgb(0x8B73FF, 0.26))
    static let neutralFill = dynamic(rgb(0x000000, 0.065), rgb(0xFFFFFF, 0.11))
    static let well = dynamic(rgb(0xFFFFFF, 0.5), rgb(0xFFFFFF, 0.06))
    static let hairline = dynamic(rgb(0x000000, 0.1), rgb(0xFFFFFF, 0.1))
    static let chipFill = dynamic(rgb(0xFFFFFF, 0.7), rgb(0xFFFFFF, 0.13))
    static let chipGhostFill = dynamic(rgb(0x000000, 0.05), rgb(0xFFFFFF, 0.08))
    static let chipEdge = dynamic(rgb(0x000000, 0.1), rgb(0xFFFFFF, 0.1))
    static let chipShadow = dynamic(rgb(0x000000, 0.18), rgb(0x000000, 0.5))
    static let countFill = dynamic(rgb(0x000000, 0.06), rgb(0xFFFFFF, 0.1))
    /// Frost laid over the glass so text reads on busy or dark backgrounds.
    static let glassVeil = dynamic(rgb(0xFFFFFF, 0.5), rgb(0x000000, 0.12))
    static let glassTint = dynamic(rgb(0xFAFAFC, 0.62), rgb(0x1E1E24, 0.5))
    static let quietTint = dynamic(rgb(0xF6F5FC, 0.6), rgb(0x221E30, 0.52))
    static let peekTint = dynamic(rgb(0xF5F5FA, 0.5), rgb(0x1E1E24, 0.42))
    static let add = dynamic(rgb(0x1A8F3C), rgb(0x5FD47E))
    static let del = dynamic(rgb(0xD0342C), rgb(0xFF7A70))
    static let hunk = dynamic(rgb(0x6D5BD0), rgb(0xB0A4FF))
    static let addFill = dynamic(rgb(0x34C759, 0.13), rgb(0x34C759, 0.16))
    static let delFill = dynamic(rgb(0xFF453A, 0.1), rgb(0xFF453A, 0.16))
    static let hunkFill = dynamic(rgb(0x6D5BD0, 0.07), rgb(0x8B73FF, 0.14))
    static let termFill = rgb(0x121218, 0.86)
    static let termInk = rgb(0xD9D9E0)
    /// Dock tab badge: red while a permission waits, purple for questions only.
    static let badgeUrgent = dynamic(rgb(0xFF3B30), rgb(0xFF453A))
    static let badgeCalm = dynamic(rgb(0x6A4CF0), rgb(0x7B61FF))
    /// Ring around a badge or glyph that overlaps the tab, close to the glass color.
    static let badgeRing = dynamic(rgb(0xF4F4F8), rgb(0x2C2C34))
    static let primaryTop = rgb(0x2B93FF)
    static let primaryBottom = rgb(0x0A72F0)
}

enum Fonts {
    static func ui(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        .systemFont(ofSize: size, weight: weight)
    }

    static func mono(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        .monospacedSystemFont(ofSize: size, weight: weight)
    }
}

/// A layer-backed view whose layer styling re-runs whenever the appearance
/// changes, so dynamic colors resolve correctly in light and dark.
class StyledView: NSView {
    var style: ((CALayer) -> Void)? { didSet { needsDisplay = true } }
    var flipsY = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    convenience init(style: @escaping (CALayer) -> Void) {
        self.init(frame: .zero)
        self.style = style
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { flipsY }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        guard let layer else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance { style?(layer) }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

@MainActor
func makeLabel(
    _ text: String, font: NSFont, color: NSColor = Palette.ink, lines: Int = 1, kern: CGFloat = 0
) -> NSTextField {
    let label = NSTextField(labelWithString: text)
    label.font = font
    label.textColor = color
    label.maximumNumberOfLines = lines
    label.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
    label.cell?.truncatesLastVisibleLine = true
    label.usesSingleLineMode = lines == 1
    if kern != 0 {
        label.attributedStringValue = NSAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: color, .kern: kern,
        ])
    }
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
}

@MainActor
func hStack(_ views: [NSView], spacing: CGFloat, align: NSLayoutConstraint.Attribute = .centerY) -> NSStackView {
    let stack = NSStackView(views: views)
    stack.orientation = .horizontal
    stack.spacing = spacing
    stack.alignment = align
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.detachesHiddenViews = true
    return stack
}

@MainActor
func fixedSize(_ view: NSView, _ width: CGFloat?, _ height: CGFloat?) {
    view.translatesAutoresizingMaskIntoConstraints = false
    if let width { view.widthAnchor.constraint(equalToConstant: width).isActive = true }
    if let height { view.heightAnchor.constraint(equalToConstant: height).isActive = true }
}

@MainActor
func hug(_ view: NSView, _ priority: NSLayoutConstraint.Priority) {
    view.setContentHuggingPriority(priority, for: .horizontal)
    view.setContentCompressionResistancePriority(priority, for: .horizontal)
}

@MainActor
func symbol(_ name: String, size: CGFloat = 10, color: NSColor = Palette.ink2) -> NSImageView {
    let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: size, weight: .medium))
    let view = NSImageView(image: image ?? NSImage())
    view.contentTintColor = color
    view.translatesAutoresizingMaskIntoConstraints = false
    view.setContentHuggingPriority(.required, for: .horizontal)
    view.setContentCompressionResistancePriority(.required, for: .horizontal)
    return view
}

/// Liquid Glass on macOS 26, a vibrant blur material before that.
@MainActor
func makeGlass(content: NSView, cornerRadius: CGFloat, tint: NSColor) -> NSView {
    if #available(macOS 26.0, *) {
        let glass = NSGlassEffectView()
        glass.cornerRadius = cornerRadius
        glass.tintColor = tint
        let wrapper = StyledView { layer in
            layer.backgroundColor = Palette.glassVeil.cgColor
            layer.cornerRadius = cornerRadius
        }
        wrapper.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(content)
        glass.contentView = wrapper
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
            content.topAnchor.constraint(equalTo: wrapper.topAnchor),
            content.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor),
            wrapper.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
            wrapper.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
            wrapper.topAnchor.constraint(equalTo: glass.topAnchor),
            wrapper.bottomAnchor.constraint(equalTo: glass.bottomAnchor),
        ])
        return glass
    }
    let blur = NSVisualEffectView()
    blur.material = .popover
    blur.blendingMode = .behindWindow
    blur.state = .active
    blur.maskImage = roundedMask(radius: cornerRadius)
    let edge = StyledView { layer in
        layer.cornerRadius = cornerRadius
        layer.borderWidth = 0.5
        layer.borderColor = Palette.hairline.cgColor
        layer.backgroundColor = tint.withAlphaComponent(tint.alphaComponent * 0.5).cgColor
    }
    for view in [edge, content] {
        view.translatesAutoresizingMaskIntoConstraints = false
        blur.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: blur.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: blur.trailingAnchor),
            view.topAnchor.constraint(equalTo: blur.topAnchor),
            view.bottomAnchor.constraint(equalTo: blur.bottomAnchor),
        ])
    }
    return blur
}

@MainActor
private func roundedMask(radius: CGFloat) -> NSImage {
    let side = radius * 2 + 1
    let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
        NSColor.black.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        return true
    }
    image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
    image.resizingMode = .stretch
    return image
}

// MARK: Key chip

/// The small keycap inside buttons and the hint strip, e.g. "⌥↩".
final class KeyChip: StyledView {
    enum Variant { case plain, onPrimary, ghost }

    init(_ keys: String, variant: Variant = .plain) {
        super.init(frame: .zero)
        let text = keys == "Esc" ? "esc" : keys
        let color: NSColor = variant == .onPrimary ? .white : Palette.ink2
        let label = makeLabel(text, font: Fonts.ui(10.5, .medium), color: color, kern: 0.4)
        addSubview(label)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 17),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 0.5),
        ])
        hug(self, .required)
        style = { layer in
            layer.cornerRadius = 4.5
            layer.borderWidth = 0.5
            switch variant {
            case .plain:
                layer.backgroundColor = Palette.chipFill.cgColor
                layer.borderColor = Palette.chipEdge.cgColor
                layer.shadowColor = Palette.chipShadow.cgColor
                layer.shadowOpacity = 1
                layer.shadowRadius = 0
                layer.shadowOffset = CGSize(width: 0, height: -0.5)
            case .onPrimary:
                layer.backgroundColor = NSColor.white.withAlphaComponent(0.22).cgColor
                layer.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor
            case .ghost:
                layer.backgroundColor = Palette.chipGhostFill.cgColor
                layer.borderColor = Palette.chipEdge.cgColor
            }
        }
    }

    override func layout() {
        super.layout()
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: 4.5, cornerHeight: 4.5, transform: nil)
    }
}

// MARK: Pill button

/// Rounded action button with an inline key chip. Clicks never take focus.
final class PillButton: StyledView {
    enum Variant { case neutral, primary, ghost, need }

    private let action: () -> Void
    private let variant: Variant
    private let gradient = CAGradientLayer()
    private var pressed = false { didSet { alphaValue = pressed ? 0.72 : 1 } }

    init(_ title: String, keys: String?, variant: Variant, height: CGFloat = 26, action: @escaping () -> Void) {
        self.action = action
        self.variant = variant
        super.init(frame: .zero)
        let color: NSColor = switch variant {
        case .primary: .white
        case .ghost: Palette.ink2
        case .need: Palette.needText
        case .neutral: Palette.ink
        }
        let label = makeLabel(title, font: Fonts.ui(12, .medium), color: color)
        var views: [NSView] = [label]
        if let keys {
            let chip = KeyChip(keys, variant: variant == .primary ? .onPrimary : (variant == .ghost ? .ghost : .plain))
            if variant == .ghost { views.insert(chip, at: 0) } else { views.append(chip) }
        }
        let row = hStack(views, spacing: 6)
        addSubview(row)
        let left: CGFloat = variant == .ghost ? 4 : 10
        let right: CGFloat = keys == nil ? 10 : 6
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: height),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: left),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -right),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        hug(self, .required)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)

        if variant == .primary {
            gradient.colors = [Palette.primaryTop.cgColor, Palette.primaryBottom.cgColor]
            gradient.cornerRadius = height / 2
            layer?.addSublayer(gradient)
        }
        style = { layer in
            layer.cornerRadius = height / 2
            switch variant {
            case .neutral:
                layer.backgroundColor = Palette.neutralFill.cgColor
                layer.borderWidth = 0.5
                layer.borderColor = Palette.dynamic(.black.withAlphaComponent(0.06), .white.withAlphaComponent(0.06)).cgColor
            case .primary:
                layer.backgroundColor = Palette.primaryBottom.cgColor
                layer.shadowColor = NSColor(srgbRed: 0, green: 0.24, blue: 0.63, alpha: 1).cgColor
                layer.shadowOpacity = 0.3
                layer.shadowRadius = 1
                layer.shadowOffset = CGSize(width: 0, height: -1)
                layer.borderWidth = 0
            case .ghost:
                layer.backgroundColor = NSColor.clear.cgColor
            case .need:
                layer.backgroundColor = Palette.needFill.cgColor
            }
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        if variant == .primary {
            layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: bounds.height / 2,
                                       cornerHeight: bounds.height / 2, transform: nil)
        }
        CATransaction.commit()
        // Keep the label and chip above the gradient.
        if let gradientIndex = layer?.sublayers?.firstIndex(of: gradient), gradientIndex != 0 {
            gradient.removeFromSuperlayer()
            layer?.insertSublayer(gradient, at: 0)
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    override func mouseDown(with event: NSEvent) { pressed = true }

    override func mouseDragged(with event: NSEvent) {
        pressed = bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        if inside { action() }
    }

    override func accessibilityPerformPress() -> Bool {
        action()
        return true
    }
}

/// Small round close button in the card corner, like the macOS notification X.
/// Subtle at rest, full strength under the pointer. Other symbols (the dock
/// chevron) reuse the same look.
final class CloseButton: StyledView {
    private let action: () -> Void
    private var hovering = false { didSet { needsDisplay = true } }
    private var pressed = false { didSet { needsDisplay = true } }

    init(symbol: String = "xmark", pointSize: CGFloat = 7.5, label: String = "Dismiss", nudgeX: CGFloat = 0,
         action: @escaping () -> Void) {
        self.action = action
        super.init(frame: NSRect(x: 0, y: 0, width: 18, height: 18))
        fixedSize(self, 18, 18)
        let mark = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: .bold)) ?? NSImage())
        mark.contentTintColor = Palette.ink2
        mark.translatesAutoresizingMaskIntoConstraints = false
        addSubview(mark)
        NSLayoutConstraint.activate([
            mark.centerXAnchor.constraint(equalTo: centerXAnchor, constant: nudgeX),
            mark.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
        toolTip = label
        style = { [unowned self] layer in
            layer.cornerRadius = 9
            layer.borderWidth = 0.5
            layer.borderColor = Palette.chipEdge.cgColor
            layer.backgroundColor = (self.pressed ? Palette.countFill : Palette.neutralFill).cgColor
            self.alphaValue = self.hovering || self.pressed ? 1 : 0.55
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { pressed = true }
    override func mouseUp(with event: NSEvent) {
        pressed = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
    }

    override func accessibilityPerformPress() -> Bool {
        action()
        return true
    }
}

/// A view that forwards a click to a closure (used for queue slivers).
final class ClickArea: NSView {
    var onClick: (() -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
}

// MARK: Provider glyph

/// Rounded brand tile with a white mark, drawn from the mockup's 24 unit SVG paths.
final class ProviderGlyph: NSView {
    private let provider: String
    private let markSize: CGFloat
    private let radius: CGFloat

    init(provider: String, size: CGFloat, markSize: CGFloat, radius: CGFloat) {
        self.provider = provider
        self.markSize = markSize
        self.radius = radius
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        fixedSize(self, size, size)
        wantsLayer = true
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.12
        layer?.shadowRadius = 1
        layer?.shadowOffset = CGSize(width: 0, height: -1)
        layer?.shadowPath = CGPath(
            roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let tile = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        switch provider {
        case "claude": Palette.hex(0xD97757).setFill(); tile.fill()
        case "codex": Palette.hex(0x111111).setFill(); tile.fill()
        case "cursor":
            NSGradient(starting: Palette.hex(0x2B2B2F), ending: Palette.hex(0x0D0D10))?.draw(in: tile, angle: -70)
        case "antigravity":
            NSGradient(colors: [Palette.hex(0x4F8CFF), Palette.hex(0x9A5CFF), Palette.hex(0xFF7A9A)],
                       atLocations: [0, 0.6, 1], colorSpace: .sRGB)?.draw(in: tile, angle: -60)
        case "grok": Palette.hex(0x1A1A1A).setFill(); tile.fill()
        case "droid": Palette.hex(0xE8590C).setFill(); tile.fill()
        default:
            NSGradient(starting: Palette.hex(0x9A9AA2), ending: Palette.hex(0x6E6E76))?.draw(in: tile, angle: -90)
        }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        (dark ? NSColor.white.withAlphaComponent(0.16) : NSColor.black.withAlphaComponent(0.18)).setStroke()
        let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: radius, yRadius: radius)
        edge.lineWidth = 0.5
        edge.stroke()

        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        let origin = (bounds.width - markSize) / 2
        context.translateBy(x: origin, y: origin)
        context.scaleBy(x: markSize / 24, y: markSize / 24)
        drawMark(scale: markSize / 24)
        context.restoreGState()
    }

    private func line(_ points: [CGPoint], width: CGFloat, closed: Bool = false) {
        let path = NSBezierPath()
        path.move(to: points[0])
        points.dropFirst().forEach { path.line(to: $0) }
        if closed { path.close() }
        path.lineWidth = width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.stroke()
    }

    private func drawMark(scale: CGFloat) {
        NSColor.white.setStroke()
        NSColor.white.setFill()
        let p = { (x: CGFloat, y: CGFloat) in CGPoint(x: x, y: y) }
        switch provider {
        case "claude":
            for (a, b) in [(p(12, 3.5), p(12, 20.5)), (p(3.5, 12), p(20.5, 12)), (p(6, 6), p(18, 18)), (p(18, 6), p(6, 18))] {
                line([a, b], width: 2.3)
            }
            line([p(8.2, 3.9), p(15.8, 20.1)], width: 1.6)
            line([p(3.9, 15.8), p(20.1, 8.2)], width: 1.6)
        case "codex":
            line([p(6, 8), p(10, 12), p(6, 16)], width: 2.2)
            line([p(12.5, 16.5), p(18, 16.5)], width: 2.2)
        case "cursor":
            line([p(12, 3.5), p(19.5, 7.8), p(19.5, 16.2), p(12, 20.5), p(4.5, 16.2), p(4.5, 7.8)], width: 1.6, closed: true)
            line([p(4.5, 7.8), p(12, 12), p(19.5, 7.8)], width: 1.6)
            line([p(12, 12), p(12, 20.5)], width: 1.6)
            let face = NSBezierPath()
            face.move(to: p(12, 12)); face.line(to: p(19.5, 7.8)); face.line(to: p(12, 3.5)); face.line(to: p(4.5, 7.8))
            face.close()
            NSColor.white.withAlphaComponent(0.9).setFill()
            face.fill()
        case "antigravity":
            let arc = NSBezierPath()
            arc.move(to: p(5, 18))
            arc.curve(to: p(12, 7), controlPoint1: p(6.8, 12), controlPoint2: p(9.2, 7))
            arc.curve(to: p(19, 18), controlPoint1: p(14.8, 7), controlPoint2: p(17.2, 12))
            arc.lineWidth = 2.2
            arc.lineCapStyle = .round
            arc.stroke()
            NSBezierPath(ovalIn: NSRect(x: 10.1, y: 5.1, width: 3.8, height: 3.8)).fill()
        default:
            let initial = String(ProviderInfo.name(provider).prefix(1))
            let font = NSFont.systemFont(ofSize: 15, weight: .bold)
            let text = NSAttributedString(string: initial, attributes: [.font: font, .foregroundColor: NSColor.white])
            let size = text.size()
            text.draw(at: NSPoint(x: 12 - size.width / 2, y: 12 - size.height / 2))
        }
    }
}

enum ProviderInfo {
    static func name(_ provider: String) -> String {
        switch provider {
        case "claude": "Claude Code"
        case "codex": "Codex"
        case "cursor": "Cursor"
        case "antigravity": "Antigravity"
        case "grok": "Grok"
        case "droid": "Droid"
        case "", "other": "Agent"
        default: provider.capitalized
        }
    }

    /// "wants to run a command" style subtitle for a permission's tool.
    static func verb(tool: String) -> String {
        switch tool.lowercased() {
        case "bash", "shell", "exec_command", "local_shell", "run_terminal_cmd": "wants to run a command"
        case "edit", "write", "multiedit", "notebookedit", "str_replace", "create_file": "wants to edit a file"
        case "apply_patch": "wants to apply a patch"
        case "read", "glob", "grep", "ls": "wants to read files"
        case "webfetch", "websearch", "fetch": "wants to use the web"
        case "terminal": "is asking for permission"
        case "": "needs permission"
        default:
            tool.hasPrefix("mcp__") ? "wants to use \(mcpName(tool))" : "wants to use \(tool)"
        }
    }

    static func mcpName(_ tool: String) -> String {
        let parts = tool.split(separator: "_", omittingEmptySubsequences: true)
        return parts.count >= 2 ? String(parts[1]) : tool
    }

    static func isLocal(_ host: String) -> Bool {
        host.isEmpty || host == "local" || host == "localhost"
    }

    static func abbreviate(path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }

    static func age(since date: Date?, now: Date = Date()) -> String {
        guard let date else { return "" }
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 5 { return "now" }
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3600 { return "\(seconds / 60)m" }
        return "\(seconds / 3600)h"
    }
}
