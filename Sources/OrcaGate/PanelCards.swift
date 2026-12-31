import AppKit
import GateCore

// The three pieces of the corner toast: the front card, the queue slivers fanned
// behind it, and the hint strip under the stack.

/// Left indent of every row under the header: glyph (30) plus gap (9).
private let indent: CGFloat = 39
private let cardPadding: CGFloat = 12

@MainActor
enum ToastLayout {
    static let collapsedWidth: CGFloat = 360
    static let expandedWidth: CGFloat = 440
    static let cardRadius: CGFloat = 20
    /// How far each queue sliver tucks under the card above it.
    static let peekTuck: CGFloat = 16
}

// MARK: Front card

@MainActor
final class ToastCard {
    let view: NSView
    private(set) var timeLabel: NSTextField?
    /// Scrollable text views shown when expanded, so the panel can take key for copy.
    private(set) var textViews: [NSTextView] = []

    private let state: PanelState
    private let width: CGFloat
    private let rowWidth: CGFloat
    private let maxBoxHeight: CGFloat
    private let onKey: (Key) -> Void
    private let onClose: () -> Void
    private let onDock: () -> Void
    private let onSendReply: (String) -> Void
    private let content = NSStackView()
    private var replyField: NSTextField?

    init(state: PanelState, maxBoxHeight: CGFloat, onKey: @escaping (Key) -> Void, onClose: @escaping () -> Void,
         onDock: @escaping () -> Void, onSendReply: @escaping (String) -> Void = { _ in }) {
        self.state = state
        self.onKey = onKey
        self.onClose = onClose
        self.onDock = onDock
        self.onSendReply = onSendReply
        self.maxBoxHeight = maxBoxHeight
        width = state.expanded ? ToastLayout.expandedWidth : ToastLayout.collapsedWidth
        rowWidth = width - cardPadding * 2 - indent

        content.orientation = .vertical
        content.alignment = .trailing
        content.spacing = 0
        content.translatesAutoresizingMaskIntoConstraints = false
        // Padding lives on a wrapper: NSStackView's trailing alignment ignores edgeInsets.right.
        let padded = NSView()
        padded.translatesAutoresizingMaskIntoConstraints = false
        padded.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: padded.leadingAnchor, constant: cardPadding),
            content.trailingAnchor.constraint(equalTo: padded.trailingAnchor, constant: -cardPadding),
            content.topAnchor.constraint(equalTo: padded.topAnchor, constant: 12),
            content.bottomAnchor.constraint(equalTo: padded.bottomAnchor, constant: -11),
        ])

        let tint = state.kind == .attention ? Palette.quietTint : Palette.glassTint
        view = makeGlass(content: padded, cornerRadius: ToastLayout.cardRadius, tint: tint)
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalToConstant: width).isActive = true
        build()
    }

    private func add(_ row: NSView, top: CGFloat, indented: Bool = true) {
        let previous = content.arrangedSubviews.last
        content.addArrangedSubview(row)
        if let previous { content.setCustomSpacing(top, after: previous) }
        row.widthAnchor.constraint(equalToConstant: indented ? rowWidth : width - cardPadding * 2).isActive = true
    }

    private func build() {
        add(header(), top: 0, indented: false)
        if let meta = metaRow() { add(meta, top: 9) }
        switch state.kind {
        case .permission:
            add(toolRow(), top: 9)
            if state.expanded { addPermissionDetail() }
        case .attention:
            if state.isRequest {
                addChatRequest()
            } else if state.expanded {
                addAttentionDetail()
            } else {
                let quote = makeLabel(oneParagraph(state.summary), font: Fonts.ui(12.5), lines: 3)
                quote.preferredMaxLayoutWidth = rowWidth
                add(quote, top: 8)
            }
        }
        if state.expanded {
            let divider = StyledView { $0.backgroundColor = Palette.hairline.cgColor }
            fixedSize(divider, nil, 0.5)
            add(divider, top: 12)
        }
        // Rows with three or four buttons use the full card width so the chips never squeeze.
        let wideActions = state.expanded || state.kind == .attention
        add(actions(), top: state.expanded ? 10 : (state.kind == .attention ? 9 : 10), indented: !wideActions)
    }

    // MARK: Rows

    private func header() -> NSView {
        let glyph = ProviderGlyph(provider: state.provider, size: 30, markSize: 18, radius: 8)
        let name = makeLabel(ProviderInfo.name(state.provider), font: Fonts.ui(13, .semibold))
        let subtitle: NSView
        if state.kind == .attention {
            let tag = makeLabel(attentionTag, font: Fonts.ui(11, .semibold), color: Palette.need)
            subtitle = hStack([NeedDot(), tag], spacing: 6)
        } else {
            subtitle = makeLabel(ProviderInfo.verb(tool: state.tool), font: Fonts.ui(12), color: Palette.ink2)
        }
        let titles = NSStackView(views: [name, subtitle])
        titles.orientation = .vertical
        titles.alignment = .leading
        titles.spacing = 1
        titles.setHuggingPriority(.defaultLow, for: .horizontal)
        titles.setClippingResistancePriority(.defaultLow, for: .horizontal)
        hug(name, .defaultLow)

        let trailing: NSView
        if state.count > 1 {
            trailing = countChip()
        } else {
            let time = makeLabel(ProviderInfo.age(since: state.since), font: Fonts.ui(11), color: Palette.ink3)
            hug(time, .required)
            timeLabel = time
            trailing = time
        }
        let close = CloseButton(action: onClose)
        close.toolTip = state.kind == .attention ? "Dismiss (⌥⌫)" : "Hide and let \(ProviderInfo.name(state.provider)) ask in Orca"
        let dock = CloseButton(symbol: "chevron.right", pointSize: 7.5, label: "Dock to the side", nudgeX: 0.5, action: onDock)
        dock.toolTip = "Dock to the side (⌥→)"
        let corner = hStack([trailing, dock, close], spacing: 6)

        // Plain constraints: glyph and titles on the left, time or count plus X pinned right.
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        for view in [glyph, titles, corner] { row.addSubview(view) }
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 32),
            glyph.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            glyph.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            titles.leadingAnchor.constraint(equalTo: glyph.trailingAnchor, constant: 9),
            titles.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            titles.trailingAnchor.constraint(lessThanOrEqualTo: corner.leadingAnchor, constant: -8),
            corner.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            corner.topAnchor.constraint(equalTo: row.topAnchor),
        ])
        return row
    }

    private var attentionTag: String {
        if state.isRequest { return "Needs permission" }
        let text = state.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix("?") { return "Asked you a question" }
        if text.lowercased().contains("plan") { return "Plan ready for review" }
        return "Waiting for you"
    }

    private func countChip() -> NSView {
        let label = makeLabel("1 of \(state.count)", font: Fonts.ui(10.5, .semibold), color: Palette.ink2, kern: 0.1)
        let chip = StyledView { layer in
            layer.backgroundColor = Palette.countFill.cgColor
            layer.cornerRadius = 9
        }
        chip.translatesAutoresizingMaskIntoConstraints = false
        chip.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: chip.leadingAnchor, constant: 7),
            label.trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: -7),
            label.topAnchor.constraint(equalTo: chip.topAnchor, constant: 3),
            label.bottomAnchor.constraint(equalTo: chip.bottomAnchor, constant: -3),
        ])
        hug(chip, .required)
        return chip
    }

    private func metaRow() -> NSView? {
        var items: [NSView] = []
        func dot() -> NSView {
            let dot = StyledView { layer in
                layer.backgroundColor = Palette.ink3.cgColor
                layer.cornerRadius = 1.25
            }
            fixedSize(dot, 2.5, 2.5)
            return dot
        }
        func item(_ icon: String?, _ text: String, priority: Float, maxWidth: CGFloat? = nil) -> NSView {
            let label = makeLabel(text, font: Fonts.ui(11), color: Palette.ink2)
            hug(label, NSLayoutConstraint.Priority(priority))
            var views: [NSView] = [label]
            if let icon { views.insert(symbol(icon, size: 9.5, color: Palette.ink3), at: 0) }
            let stack = hStack(views, spacing: 3)
            hug(stack, NSLayoutConstraint.Priority(priority))
            if let maxWidth { stack.widthAnchor.constraint(lessThanOrEqualToConstant: maxWidth).isActive = true }
            return stack
        }
        func append(_ view: NSView) {
            if !items.isEmpty { items.append(dot()) }
            items.append(view)
        }
        if !state.workspace.isEmpty { append(item("folder", state.workspace, priority: 600)) }
        append(hostChip(state.host, compact: false))
        let isTerminal = state.tool == "Terminal"
        if isTerminal && state.kind == .permission && state.expanded { append(item("terminal", "Terminal", priority: 700)) }
        if !state.title.isEmpty {
            let showIcon = !(isTerminal && state.expanded)
            append(item(showIcon ? (isTerminal ? "terminal" : "bubble.left") : nil, state.title, priority: 250,
                        maxWidth: state.expanded ? 200 : 170))
        }
        guard !items.isEmpty else { return nil }
        return hStack(items, spacing: 5)
    }

    private func toolRow() -> NSView {
        let tool = makeLabel(state.tool.isEmpty ? "Tool" : state.tool, font: Fonts.ui(11, .semibold), color: Palette.ink2)
        hug(tool, .required)
        let separator = StyledView { $0.backgroundColor = Palette.hairline.cgColor }
        fixedSize(separator, 1, 13)
        let code = makeLabel(oneParagraph(state.summary), font: Fonts.mono(11.5, .medium))
        hug(code, .defaultLow)
        let row = hStack([tool, separator, code], spacing: 7)
        let well = wellView(radius: 9)
        well.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: well.leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(lessThanOrEqualTo: well.trailingAnchor, constant: -8),
            row.topAnchor.constraint(equalTo: well.topAnchor, constant: 6),
            row.bottomAnchor.constraint(equalTo: well.bottomAnchor, constant: -6),
        ])
        well.toolTip = state.summary
        return well
    }

    private func actions() -> NSView {
        var left: [NSView] = []
        var right: [NSView] = []
        let key = onKey
        switch (state.kind, state.expanded) {
        case (.permission, false):
            left = [PillButton("Details", keys: "⌥↓", variant: .ghost) { key(.optDown) }]
            right = [
                PillButton("Deny", keys: "⌥⌫", variant: .neutral) { key(.optDelete) },
                PillButton("Allow", keys: "⌥↩", variant: .primary) { key(.optReturn) },
            ]
        case (.permission, true):
            left = [
                PillButton("Collapse", keys: "⌥↑", variant: .ghost) { key(.optUp) },
                PillButton("Open in Orca", keys: "⌥O", variant: .ghost) { key(.optO) },
            ]
            right = [
                PillButton("Deny", keys: "esc", variant: .neutral) { key(.optDelete) },
                PillButton("Allow", keys: "⌥↩", variant: .primary) { key(.optReturn) },
            ]
        case (.attention, false):
            if state.isChat || hasMoreDetail || state.summary.count > 140 {
                let label = state.isChat && !state.isRequest ? "Reply" : "More"
                left = [PillButton(label, keys: "⌥↓", variant: .ghost) { key(.optDown) }]
            }
            right = [
                PillButton("Dismiss", keys: "⌥⌫", variant: .neutral) { key(.optDelete) },
                PillButton("Go to thread", keys: "⌥↩", variant: .need) { key(.optReturn) },
            ]
        case (.attention, true):
            left = [PillButton("Collapse", keys: "⌥↑", variant: .ghost) { key(.optUp) }]
            right = [
                PillButton("Dismiss", keys: "⌥⌫", variant: .neutral) { key(.optDelete) },
                PillButton("Go to thread", keys: "⌥↩", variant: .need) { key(.optReturn) },
            ]
        }
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        row.setViews(left, in: .leading)
        row.setViews(right, in: .trailing)
        fixedSize(row, nil, 26)
        return row
    }

    private var hasMoreDetail: Bool {
        let detail = state.detail.trimmingCharacters(in: .whitespacesAndNewlines)
        return !detail.isEmpty && detail != state.summary.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Expanded sections

    private func addPermissionDetail() {
        if state.tool == "Terminal" {
            let screen = TextBox.screen(state.detail.isEmpty ? state.summary : state.detail)
            add(section("Terminal screen", right: "raw, as \(ProviderInfo.name(state.provider)) shows it",
                        box: TextBox(screen, style: .terminal, width: rowWidth, maxHeight: maxBoxHeight)), top: 11)
            return
        }
        let title = switch state.tool.lowercased() {
        case "bash", "shell", "exec_command", "local_shell", "run_terminal_cmd": "Command"
        case "edit", "write", "multiedit", "notebookedit": "File"
        case "apply_patch": "Patch"
        default: "Request"
        }
        let body = state.detail.isEmpty ? state.summary : state.detail
        let right = state.cwd.isEmpty ? "" : ProviderInfo.abbreviate(path: state.cwd)
        add(section(title, right: right,
                    box: TextBox(TextBox.code(body), style: .well, width: rowWidth, maxHeight: maxBoxHeight)), top: 11)
    }

    /// The whole pending command, scrollable. No reply field: a message would only
    /// queue behind the prompt.
    private func addChatRequest() {
        let box = TextBox(TextBox.code(state.summary), style: .well, width: rowWidth,
                          maxHeight: state.expanded ? maxBoxHeight : min(maxBoxHeight, 90))
        add(section("Permission request", right: "answer in Orca", box: box), top: 10)
    }

    private func addAttentionDetail() {
        if state.isChat {
            let body = state.chatTranscript ?? state.summary
            let heading = state.chatTranscript == nil ? "Latest message" : "Chat thread"
            let boxHeight = min(maxBoxHeight, 170)
            let box = TextBox(TextBox.prose(body), style: .plain, width: rowWidth, maxHeight: boxHeight)
            add(section(heading, right: "from Orca chat", box: box), top: 10)
            add(replyRow(), top: 9)
            if let error = state.chatError, !error.isEmpty {
                let label = makeLabel(error, font: Fonts.ui(11), color: Palette.need, lines: 2)
                label.preferredMaxLayoutWidth = rowWidth
                add(label, top: 6)
            }
            return
        }
        let quoteHeight = hasMoreDetail ? min(maxBoxHeight, 140) : maxBoxHeight
        let quote = TextBox(TextBox.prose(state.summary), style: .plain, width: rowWidth, maxHeight: quoteHeight)
        textViews.append(quote.textView)
        add(quote, top: 8)
        if hasMoreDetail {
            let screen = TextBox.screen(state.detail)
            add(section("Terminal screen", right: "last read",
                        box: TextBox(screen, style: .terminal, width: rowWidth, maxHeight: maxBoxHeight - quoteHeight / 2)),
                top: 11)
        }
    }

    private func replyRow() -> NSView {
        let field = NSTextField()
        field.translatesAutoresizingMaskIntoConstraints = false
        field.placeholderString = "Reply to \(ProviderInfo.name(state.provider))…"
        field.font = Fonts.ui(12)
        field.textColor = Palette.ink
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.isEnabled = !state.chatSending
        field.lineBreakMode = .byTruncatingTail
        field.target = self
        field.action = #selector(submitReply)
        replyField = field

        let well = wellView(radius: 9)
        well.addSubview(field)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: well.leadingAnchor, constant: 9),
            field.trailingAnchor.constraint(equalTo: well.trailingAnchor, constant: -9),
            field.topAnchor.constraint(equalTo: well.topAnchor, constant: 6),
            field.bottomAnchor.constraint(equalTo: well.bottomAnchor, constant: -6),
        ])
        well.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let sendTitle = state.chatSending ? "Sending…" : "Send"
        let send = PillButton(sendTitle, keys: "↩", variant: .primary) { [weak self] in
            self?.submitReply()
        }
        send.alphaValue = state.chatSending ? 0.55 : 1
        hug(send, .required)
        let row = hStack([well, send], spacing: 6)
        row.alignment = .centerY
        return row
    }

    @objc private func submitReply() {
        guard !state.chatSending, let text = replyField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty
        else { return }
        onSendReply(text)
    }

    private func section(_ title: String, right: String, box: TextBox) -> NSView {
        textViews.append(box.textView)
        let heading = makeLabel(title.uppercased(), font: Fonts.ui(10, .semibold), color: Palette.ink3, kern: 0.7)
        let detail = makeLabel(right, font: Fonts.ui(11, .medium), color: Palette.ink3)
        detail.lineBreakMode = .byTruncatingHead
        hug(detail, .defaultLow)
        hug(heading, .required)
        let head = NSStackView()
        head.orientation = .horizontal
        head.translatesAutoresizingMaskIntoConstraints = false
        head.setViews([heading], in: .leading)
        head.setViews([detail], in: .trailing)
        let stack = NSStackView(views: [head, box])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        head.widthAnchor.constraint(equalToConstant: rowWidth).isActive = true
        return stack
    }

    private func oneParagraph(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines).filter { !$0.isEmpty }.joined(separator: " ↵ ")
    }
}

@MainActor
func wellView(radius: CGFloat) -> StyledView {
    let well = StyledView { layer in
        layer.backgroundColor = Palette.well.cgColor
        layer.cornerRadius = radius
        layer.borderWidth = 0.5
        layer.borderColor = Palette.hairline.cgColor
    }
    well.translatesAutoresizingMaskIntoConstraints = false
    return well
}

@MainActor
func hostChip(_ host: String, compact: Bool) -> NSView {
    let local = ProviderInfo.isLocal(host)
    let color = local ? Palette.ink2 : Palette.remote
    let label = makeLabel(local ? "This Mac" : host, font: Fonts.ui(compact ? 10 : 11, .medium), color: color)
    var views: [NSView] = [label]
    if !compact { views.insert(symbol(local ? "laptopcomputer" : "server.rack", size: 9, color: color), at: 0) }
    let row = hStack(views, spacing: 4)
    let chip = StyledView { layer in
        layer.backgroundColor = (local ? Palette.localFill : Palette.remoteFill).cgColor
        layer.cornerRadius = compact ? 5 : 6
    }
    chip.translatesAutoresizingMaskIntoConstraints = false
    chip.addSubview(row)
    NSLayoutConstraint.activate([
        row.leadingAnchor.constraint(equalTo: chip.leadingAnchor, constant: compact ? 5 : 5),
        row.trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: compact ? -5 : -6),
        row.topAnchor.constraint(equalTo: chip.topAnchor, constant: 1),
        row.bottomAnchor.constraint(equalTo: chip.bottomAnchor, constant: -1),
    ])
    hug(chip, .required)
    hug(label, .required)
    return chip
}

/// Purple "needs you" dot with its soft halo.
final class NeedDot: NSView {
    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 12, height: 12))
        fixedSize(self, 12, 12)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            Palette.needHalo.setFill()
            NSBezierPath(ovalIn: bounds).fill()
            Palette.need.setFill()
            NSBezierPath(ovalIn: bounds.insetBy(dx: 3, dy: 3)).fill()
        }
    }
}

// MARK: Scrollable, selectable text

/// Full request text in the expanded card: selectable, scrollable, height capped.
final class TextBox: StyledView {
    enum Style { case well, terminal, plain }

    let textView: NSTextView

    init(_ text: NSAttributedString, style: Style, width: CGFloat, maxHeight: CGFloat) {
        let wraps = style != .terminal
        let inset = style == .plain ? NSSize(width: 0, height: 0) : NSSize(width: 9, height: 7)
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = !wraps
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.scrollerKnobStyle = style == .terminal ? .light : .default
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let contentWidth = width
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: contentWidth, height: 10))
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.isRichText = true
        textView.textContainerInset = inset
        textView.textContainer?.lineFragmentPadding = 0
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = !wraps
        textView.minSize = NSSize(width: contentWidth, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        if wraps {
            textView.textContainer?.widthTracksTextView = false
            textView.textContainer?.containerSize = NSSize(width: contentWidth - inset.width * 2, height: .greatestFiniteMagnitude)
            textView.maxSize = NSSize(width: contentWidth, height: CGFloat.greatestFiniteMagnitude)
        } else {
            textView.textContainer?.widthTracksTextView = false
            textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        }
        textView.textStorage?.setAttributedString(text)
        textView.selectedTextAttributes = [
            .backgroundColor: style == .terminal ? NSColor.white.withAlphaComponent(0.22) : NSColor.selectedTextBackgroundColor,
        ]
        if let container = textView.textContainer, let manager = textView.layoutManager {
            manager.ensureLayout(for: container)
            let used = manager.usedRect(for: container)
            let docWidth = wraps ? contentWidth : max(contentWidth, used.width + inset.width * 2)
            textView.frame.size = NSSize(width: docWidth, height: used.height + inset.height * 2)
        }
        scroll.documentView = textView
        self.textView = textView
        super.init(frame: .zero)

        let height = min(maxHeight, ceil(textView.frame.height))
        addSubview(scroll)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: width),
            heightAnchor.constraint(equalToConstant: max(height, 20)),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        if style == .terminal, textView.frame.height > height {
            // The live prompt sits at the bottom of a screen capture.
            textView.scroll(NSPoint(x: 0, y: textView.frame.height - height))
        }
        self.style = { layer in
            layer.cornerRadius = 9
            layer.masksToBounds = true
            switch style {
            case .well:
                layer.backgroundColor = Palette.dynamic(.white.withAlphaComponent(0.62), .white.withAlphaComponent(0.06)).cgColor
                layer.borderWidth = 0.5
                layer.borderColor = Palette.hairline.cgColor
            case .terminal:
                layer.backgroundColor = Palette.termFill.cgColor
                layer.borderWidth = 0.5
                layer.borderColor = NSColor.white.withAlphaComponent(0.08).cgColor
            case .plain:
                layer.backgroundColor = NSColor.clear.cgColor
            }
        }
    }

    private static func paragraph(lineHeight: CGFloat) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = lineHeight
        style.maximumLineHeight = lineHeight
        return style
    }

    static func prose(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text.trimmingCharacters(in: .whitespacesAndNewlines), attributes: [
            .font: Fonts.ui(12.5), .foregroundColor: Palette.ink, .paragraphStyle: paragraph(lineHeight: 18),
        ])
    }

    /// Monospaced request text; patch and diff lines get add, delete and hunk colors.
    static func code(_ text: String) -> NSAttributedString {
        let font = Fonts.mono(11)
        let result = NSMutableAttributedString()
        let lines = text.trimmingCharacters(in: .newlines).components(separatedBy: "\n")
        let looksLikeDiff = lines.contains { $0.hasPrefix("@@") || $0.hasPrefix("*** ") }
        for (index, line) in lines.enumerated() {
            var color = Palette.ink
            if looksLikeDiff {
                if line.hasPrefix("@@") { color = Palette.hunk }
                else if line.hasPrefix("***") || line.hasPrefix("+++") || line.hasPrefix("---") { color = Palette.ink2 }
                else if line.hasPrefix("+") { color = Palette.add }
                else if line.hasPrefix("-") { color = Palette.del }
                else { color = Palette.ink2 }
            }
            result.append(NSAttributedString(string: line + (index < lines.count - 1 ? "\n" : ""), attributes: [
                .font: font, .foregroundColor: color, .paragraphStyle: paragraph(lineHeight: 17.6),
            ]))
        }
        return result
    }

    /// Raw terminal screen: trailing blank lines dropped, light on dark.
    static func screen(_ text: String) -> NSAttributedString {
        var lines = text.components(separatedBy: "\n").map { line in
            var line = Substring(line)
            while line.last?.isWhitespace == true { line = line.dropLast() }
            return String(line)
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        while lines.first?.isEmpty == true { lines.removeFirst() }
        let font = Fonts.mono(10.8)
        let result = NSMutableAttributedString()
        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            var color = Palette.termInk
            if trimmed.hasPrefix("›") || trimmed.hasPrefix("❯") || trimmed.hasPrefix(">") {
                color = .white
            } else if trimmed.hasPrefix("●") || trimmed.hasPrefix("⏺") {
                color = Palette.hex(0xFFD479)
            } else if trimmed.hasPrefix("│") || trimmed.hasPrefix("╭") || trimmed.hasPrefix("╰") {
                color = Palette.hex(0x8B8B98)
            }
            result.append(NSAttributedString(string: line + (index < lines.count - 1 ? "\n" : ""), attributes: [
                .font: font, .foregroundColor: color, .paragraphStyle: paragraph(lineHeight: 16.7),
            ]))
        }
        return result
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

// MARK: Queue sliver

@MainActor
enum PeekFactory {
    static func make(_ peek: PanelState.Peek, width: CGFloat, onClick: @escaping () -> Void) -> NSView {
        let glyph = ProviderGlyph(provider: peek.provider, size: 16, markSize: 11, radius: 4.5)
        let name = makeLabel(ProviderInfo.name(peek.provider), font: Fonts.ui(11, .semibold))
        hug(name, .required)
        var views: [NSView] = [glyph, name]
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 7
        row.translatesAutoresizingMaskIntoConstraints = false
        switch peek.kind {
        case .permission:
            if !ProviderInfo.isLocal(peek.host) { views.append(hostChip(peek.host, compact: true)) }
            let text = [peek.tool, peek.summary.components(separatedBy: .newlines).first ?? ""]
                .filter { !$0.isEmpty }.joined(separator: " · ")
            let code = makeLabel(text, font: Fonts.mono(10.5, .medium))
            hug(code, .defaultLow)
            views.append(code)
            row.setViews(views, in: .leading)
        case .attention:
            let tag = makeLabel("needs you", font: Fonts.ui(11, .semibold), color: Palette.need)
            views.append(hStack([NeedDot(), tag], spacing: 4))
            row.setViews(views, in: .leading)
            let kind = peek.summary.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") ? "question" : "waiting"
            row.setViews([makeLabel(kind, font: Fonts.ui(11), color: Palette.ink2)], in: .trailing)
        }

        let container = ClickArea()
        container.onClick = onClick
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            row.topAnchor.constraint(equalTo: container.topAnchor, constant: ToastLayout.peekTuck + 4),
            row.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -7),
            row.heightAnchor.constraint(equalToConstant: 16),
        ])
        let glass = makeGlass(content: container, cornerRadius: 18, tint: Palette.peekTint)
        glass.translatesAutoresizingMaskIntoConstraints = false
        glass.widthAnchor.constraint(equalToConstant: width).isActive = true
        glass.toolTip = peek.summary
        return glass
    }
}

// MARK: Hint strip

@MainActor
enum HintStrip {
    static func make(_ hints: [PanelState.Hint]) -> NSView {
        var seen: Set<String> = []
        let unique = ordered(hints).filter { seen.insert(label(for: $0)).inserted }
        let items = unique.map { hint -> NSView in
            hStack([KeyChip(hint.keys), makeLabel(label(for: hint), font: Fonts.ui(11), color: Palette.ink2)], spacing: 5)
        }
        let row = hStack(items, spacing: 10)
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            row.topAnchor.constraint(equalTo: container.topAnchor, constant: 6),
            row.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -6),
        ])
        let glass = makeGlass(content: container, cornerRadius: 14, tint: Palette.glassTint)
        glass.translatesAutoresizingMaskIntoConstraints = false
        return glass
    }

    /// "Next" leads, as in the mockup; everything else keeps the controller's order.
    private static func ordered(_ hints: [PanelState.Hint]) -> [PanelState.Hint] {
        hints.filter { $0.keys == "⌥⇥" } + hints.filter { $0.keys != "⌥⇥" }
    }

    private static func label(for hint: PanelState.Hint) -> String {
        switch hint.label {
        case "Approve": "Allow"
        case "Details": "Expand"
        case "Less": "Collapse"
        case "Open thread": "Open"
        default: hint.label
        }
    }
}

// MARK: Clear all

/// Small glass capsule under the stack, shown with two or more cards. Sends the
/// same command as Option-Shift-Delete: nothing is approved or denied.
@MainActor
enum ClearAllButton {
    static func make(count: Int, action: @escaping () -> Void) -> NSView {
        let button = PillButton("Clear all", keys: "⌥⇧⌫", variant: .ghost, height: 22, action: action)
        button.toolTip = "Clear all \(count) without approving anything (⌥⇧⌫). Hook requests go back to the agent's own prompt."
        button.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(button)
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 4),
            button.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -4),
            button.topAnchor.constraint(equalTo: container.topAnchor, constant: 3),
            button.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -3),
        ])
        let glass = makeGlass(content: container, cornerRadius: 14, tint: Palette.glassTint)
        glass.translatesAutoresizingMaskIntoConstraints = false
        return glass
    }
}
