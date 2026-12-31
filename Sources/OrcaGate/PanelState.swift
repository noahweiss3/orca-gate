import Foundation

/// Everything the panel needs to draw, as plain values. The view layer lives in
/// PanelView.swift and the Panel*.swift helpers.
struct PanelState: Equatable {
    enum Kind: Equatable {
        case permission
        case attention
    }

    var kind: Kind
    var provider: String
    var workspace: String
    var host: String
    var title: String
    var tool: String
    var summary: String
    /// Hook detail or raw screen text, shown when expanded.
    var detail: String
    var count: Int
    var expanded: Bool
    var hints: [Hint]
    /// Working directory of the request, shown in the expanded header.
    var cwd: String = ""
    /// When the item first appeared, for the "now / 12s / 2m" label.
    var since: Date?
    /// The rest of the queue in order, drawn as slivers behind the front card.
    var queued: [Peek] = []
    /// Collapsed to a small tab at the right screen edge. No card is visible and no
    /// action hotkeys are live; only Option-Left (or a click) brings the stack back.
    var docked = false
    /// Which tab design to draw while docked.
    var dockStyle: DockStyle = .pill
    /// True when an attention item belongs to an Orca chat (supports inline read/reply).
    var isChat = false
    /// Recent conversation entries loaded from `orca agent read`, shown when expanded.
    var chatTranscript: String?
    /// True while an inline reply is being sent to the chat agent.
    var chatSending = false
    /// Last error from sending an inline reply, shown inline.
    var chatError: String?
    /// The chat is waiting for permission to run `summary`. Orca only lets a person
    /// answer that in its own apps, so the card shows it without Allow or Deny.
    var isRequest = false

    /// True when any waiting item is a permission, so the badge reads as urgent.
    var hasPermission: Bool {
        kind == .permission || queued.contains { $0.kind == .permission }
    }

    struct Hint: Equatable {
        var keys: String
        var label: String
    }

    /// One queued item behind the front card.
    struct Peek: Equatable {
        var kind: Kind
        var provider: String
        var host: String
        var tool: String
        var summary: String
    }
}

/// The dock tab designs, selectable at runtime from Settings so they can be compared.
enum DockStyle: String, CaseIterable {
    /// A: slim vertical pill, icon over chevron and count.
    case pill
    /// B: half-circle bump on the edge with a badge on its rim.
    case bump
    /// C: compact square glass tile, chevron at the left edge, badge on the icon.
    case tile
    /// D: horizontal strip that also shows which agents are waiting.
    case strip

    var letter: String {
        switch self {
        case .pill: "A"
        case .bump: "B"
        case .tile: "C"
        case .strip: "D"
        }
    }

    var name: String {
        switch self {
        case .pill: "Slim pill"
        case .bump: "Edge bump"
        case .tile: "Glass tile"
        case .strip: "Agent strip"
        }
    }

    /// Menu title, e.g. "A: Slim pill".
    var title: String { "\(letter): \(name)" }
}

/// The panel surface. Implementations own all view code.
@MainActor
protocol GatePanel: AnyObject {
    func show(_ state: PanelState)
    func hide()
    /// One-shot nudge on the dock tab when a request arrives while docked.
    func pulse()
}
