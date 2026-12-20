import Foundation

/// Everything the panel needs to draw, as plain values. The view layer
/// (PanelView.swift) is a placeholder that a later design pass replaces.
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

    struct Hint: Equatable {
        var keys: String
        var label: String
    }
}

/// The panel surface. Implementations own all view code.
@MainActor
protocol GatePanel: AnyObject {
    func show(_ state: PanelState)
    func hide()
}
