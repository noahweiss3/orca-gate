import AppKit

/// PLACEHOLDER visuals. A separate design pass replaces this file; keep all
/// view code here, behind `GatePanel`.
@MainActor
final class PanelView: GatePanel {
    private let panel: GateNSPanel
    private let titleLabel = NSTextField(labelWithString: "")
    private let metaLabel = NSTextField(labelWithString: "")
    private let summaryLabel = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")
    private let hintsLabel = NSTextField(labelWithString: "")
    private let detailScroll = NSScrollView()
    private let detailText = NSTextView()
    private let stack = NSStackView()
    private let onClick: () -> Void

    private let width: CGFloat = 560
    private let collapsedHeight: CGFloat = 118
    private let expandedHeight: CGFloat = 380

    init(onClick: @escaping () -> Void) {
        self.onClick = onClick
        panel = GateNSPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: collapsedHeight),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered, defer: true
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        buildViews()
    }

    private var lastState: PanelState?

    func show(_ state: PanelState) {
        // Refreshes arrive every poll; skip identical states so scrolling is kept.
        guard state != lastState || !panel.isVisible else { return }
        lastState = state
        titleLabel.stringValue = state.title.isEmpty ? state.provider.capitalized : state.title
        metaLabel.stringValue = [state.provider, state.workspace, state.host]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        summaryLabel.stringValue = state.tool.isEmpty ? state.summary : "\(state.tool): \(state.summary)"
        countLabel.stringValue = state.count > 1 ? "+\(state.count - 1) more" : ""
        hintsLabel.stringValue = state.hints.map { "\($0.keys) \($0.label)" }.joined(separator: "    ")
        detailText.string = state.detail
        detailScroll.isHidden = !state.expanded

        let height = state.expanded ? expandedHeight : collapsedHeight
        position(height: height)
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func hide() {
        lastState = nil
        panel.orderOut(nil)
    }

    private func position(height: CGFloat) {
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }
        let frame = NSRect(
            x: visible.midX - width / 2, y: visible.maxY - height - 8, width: width, height: height
        )
        panel.setFrame(frame, display: true)
    }

    private func buildViews() {
        let background = NSVisualEffectView()
        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 12
        background.layer?.masksToBounds = true
        panel.contentView = background

        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        metaLabel.font = .systemFont(ofSize: 11)
        metaLabel.textColor = .secondaryLabelColor
        metaLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        summaryLabel.lineBreakMode = .byTruncatingTail
        countLabel.font = .systemFont(ofSize: 11, weight: .medium)
        countLabel.textColor = .secondaryLabelColor
        countLabel.alignment = .right
        hintsLabel.font = .systemFont(ofSize: 11)
        hintsLabel.textColor = .tertiaryLabelColor
        hintsLabel.lineBreakMode = .byTruncatingTail

        detailText.isEditable = false
        detailText.isSelectable = false
        detailText.drawsBackground = false
        detailText.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        detailText.textContainerInset = NSSize(width: 4, height: 4)
        detailText.isVerticallyResizable = true
        detailText.autoresizingMask = [.width]
        detailText.textContainer?.widthTracksTextView = true
        detailScroll.documentView = detailText
        detailScroll.hasVerticalScroller = true
        detailScroll.drawsBackground = false
        detailScroll.borderType = .noBorder
        detailScroll.isHidden = true

        let header = NSStackView(views: [titleLabel, countLabel])
        header.orientation = .horizontal
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        countLabel.setContentHuggingPriority(.required, for: .horizontal)

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 10, right: 14)
        for view in [header, metaLabel, summaryLabel, detailScroll, hintsLabel] as [NSView] {
            stack.addArrangedSubview(view)
        }
        stack.setCustomSpacing(8, after: summaryLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            stack.topAnchor.constraint(equalTo: background.topAnchor),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28),
            detailScroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28),
            detailScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 200),
        ])

        let click = NSClickGestureRecognizer(target: ClickTarget.shared, action: #selector(ClickTarget.clicked))
        ClickTarget.shared.handler = { [weak self] in self?.onClick() }
        background.addGestureRecognizer(click)
    }
}

/// Never takes key focus, so showing it does not steal keystrokes from the user's app.
final class GateNSPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class ClickTarget: NSObject {
    static let shared = ClickTarget()
    var handler: (() -> Void)?

    @objc func clicked() { handler?() }
}
