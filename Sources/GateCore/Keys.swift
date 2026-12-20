import Foundation

public enum Key: CaseIterable, Hashable {
    case optReturn, optDelete, optTab, optDown, optUp, optO, escape
}

public enum Action: Equatable {
    case approve(UUID)
    case deny(UUID)
    case next
    case expand
    case collapse
    case openThread(String)
    /// Drop an attention item (question, plan, waiting) without answering it.
    case dismiss(String)
    case passThrough
    case none
}

public struct KeyRouter {
    public var expanded: Bool

    public init(expanded: Bool) {
        self.expanded = expanded
    }

    public func route(_ key: Key, queue: ApprovalQueue) -> Action {
        guard let pending = queue.current else { return .passThrough }
        switch key {
        case .optTab: return .next
        case .optDown: return .expand
        case .optUp: return .collapse
        case .optO: return .openThread(thread(for: pending))
        case .optReturn:
            if case let .permission(request) = pending { return .approve(request.id) }
            return .openThread(thread(for: pending))
        case .optDelete:
            if case let .permission(request) = pending { return .deny(request.id) }
            return .dismiss(thread(for: pending))
        case .escape:
            if expanded, case let .permission(request) = pending { return .deny(request.id) }
            return .passThrough
        }
    }

    public func registeredKeys(queue: ApprovalQueue) -> Set<Key> {
        Set(Key.allCases.filter { route($0, queue: queue) != .passThrough })
    }

    private func thread(for pending: Pending) -> String {
        switch pending {
        case let .attention(agent, _): return agent.orcaSessionId
        case let .permission(request):
            if case let .terminal(handle, _) = request.source { return handle }
            return request.sessionID
        }
    }
}
