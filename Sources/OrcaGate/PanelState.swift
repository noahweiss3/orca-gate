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

/// The panel surface. Implementations own all view code.
@MainActor
protocol GatePanel: AnyObject {
    func show(_ state: PanelState)
    func hide()
}
