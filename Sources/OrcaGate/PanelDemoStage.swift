import AppKit

/// A fake desktop behind the demo panel, so the README recording shows no real
/// windows. It covers the top-right corner of the screen, menu bar included.
@MainActor
final class DemoStage {
    private static let size = NSSize(width: 800, height: 460)
    private let window: NSWindow
    private let label = NSTextField(labelWithString: "")
    private let pill = NSView()

    var caption: String {
        get { label.stringValue }
        set {
            label.stringValue = newValue
            pill.isHidden = newValue.isEmpty
            layoutCaption()
        }
    }

    private let desktop: DemoDesktop
    private var folder: URL?
    private var shots = 0

    init() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]
        let frame = NSRect(
            x: screen.frame.maxX - Self.size.width, y: screen.frame.maxY - Self.size.height,
            width: Self.size.width, height: Self.size.height
        )
        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.level = .mainMenu
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        desktop = DemoDesktop(stage: frame, menuBarHeight: screen.frame.maxY - screen.visibleFrame.maxY)
        window.contentView = desktop
        window.setFrame(frame, display: true)

        pill.wantsLayer = true
        pill.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.78).cgColor
        pill.layer?.cornerRadius = 14
        label.font = .systemFont(ofSize: 22, weight: .semibold)
        label.textColor = .white
        pill.addSubview(label)
        pill.isHidden = true
        window.contentView?.addSubview(pill)
        window.orderFrontRegardless()
    }

    // MARK: Recording

    /// The desktop as seen through one of the panel's windows, painted inside it. The
    /// glass then looks right even when a window is captured on its own.
    func windowBackdrop() -> NSView {
        DemoDesktop(stage: desktop.stage, menuBarHeight: desktop.menuBarHeight)
    }

    func record(to folder: URL) { self.folder = folder }

    /// Saves the desktop and the panel window with its position. Only this process's
    /// windows are captured, so nothing else on screen can appear. Returns false, and
    /// saves nothing, when the panel has not settled into the expected state yet.
    func snapshot(showsPanel: Bool) -> Bool {
        guard let folder else { return true }
        let panels = NSApp.windows.filter { $0 !== window && $0.isVisible && $0.alphaValue > 0 }
        guard panels.count == (showsPanel ? 1 : 0), panels.allSatisfy({ $0.alphaValue == 1 }) else { return false }
        let name = String(format: "%02d", shots)
        for panel in panels {
            // Repaint the backdrop for where the window came to rest.
            for view in panel.contentView?.subviews ?? [] where view is DemoDesktop { view.needsDisplay = true }
            panel.displayIfNeeded()
            CATransaction.flush()
            // Position from the stage's top-left corner, in points.
            let x = Int(panel.frame.minX - desktop.stage.minX)
            let y = Int(desktop.stage.maxY - panel.frame.maxY)
            let file = folder.appendingPathComponent("\(name)-panel_\(x)_\(y).png").path
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-x", "-o", "-l", String(panel.windowNumber), file]
            try? process.run()
            process.waitUntilExit()
            guard FileManager.default.fileExists(atPath: file) else { return false }
        }
        if let bitmap = desktop.bitmapImageRepForCachingDisplay(in: desktop.bounds) {
            desktop.cacheDisplay(in: desktop.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?
                .write(to: folder.appendingPathComponent("\(name)-desktop.png"))
        }
        shots += 1
        return true
    }

    private func layoutCaption() {
        label.sizeToFit()
        let size = NSSize(width: label.frame.width + 36, height: label.frame.height + 22)
        label.setFrameOrigin(NSPoint(x: 18, y: 11))
        pill.frame = NSRect(x: 32, y: 28, width: size.width, height: size.height)
    }
}

/// Wallpaper, a plain menu bar and one agent window with sample text.
private final class DemoDesktop: NSView {
    /// The whole fake desktop in screen coordinates.
    let stage: NSRect
    let menuBarHeight: CGFloat

    init(stage: NSRect, menuBarHeight: CGFloat) {
        self.stage = stage
        self.menuBarHeight = menuBarHeight
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        // Draw the part of the desktop this view covers.
        let bounds = NSRect(origin: .zero, size: stage.size)
        if let window {
            let origin = window.convertToScreen(convert(self.bounds, to: nil)).origin
            let shift = NSAffineTransform()
            shift.translateX(by: stage.minX - origin.x, yBy: stage.minY - origin.y)
            shift.concat()
        }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let colors: [NSColor] = dark
            ? [Palette.hex(0x0D1A4D), Palette.hex(0x38246B), Palette.hex(0x14506F)]
            : [Palette.hex(0x9EC7FA), Palette.hex(0xEDCCE6), Palette.hex(0xFCEDCC)]
        NSGradient(colors: colors)?.draw(in: bounds, angle: 35)

        let ink = dark ? NSColor.white : NSColor.black
        (dark ? NSColor.black : .white).withAlphaComponent(0.28).setFill()
        NSRect(x: 0, y: bounds.maxY - menuBarHeight, width: bounds.width, height: menuBarHeight).fill()

        let card = NSRect(x: 32, y: 96, width: 330, height: bounds.maxY - menuBarHeight - 124)
        (dark ? Palette.hex(0x15171F) : .white).withAlphaComponent(0.94).setFill()
        NSBezierPath(roundedRect: card, xRadius: 12, yRadius: 12).fill()
        for (index, color) in ([0xFF5F57, 0xFEBC2E, 0x28C840] as [UInt32]).enumerated() {
            Palette.hex(color).setFill()
            NSBezierPath(ovalIn: NSRect(x: card.minX + 16 + CGFloat(index) * 18, y: card.maxY - 26, width: 11, height: 11)).fill()
        }
        let lines: [(String, CGFloat)] = [
            ("acme-web", 0.5), ("", 0), ("> fix the checkout tests", 0.95), ("", 0),
            ("Found the bug in cart.ts.", 0.75), ("Updated the tax rounding.", 0.75),
            ("Next: run the test suite.", 0.75),
        ]
        for (index, line) in lines.enumerated() {
            (line.0 as NSString).draw(
                at: NSPoint(x: card.minX + 18, y: card.maxY - 62 - CGFloat(index) * 24),
                withAttributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 14, weight: .regular),
                    .foregroundColor: ink.withAlphaComponent(line.1),
                ]
            )
        }
    }
}
