import Foundation

public enum Pending {
    case permission(PermissionRequest)
    case attention(OrcaAgent, prompt: String)

    fileprivate var id: UUID {
        switch self {
        case let .permission(request): return request.id
        case let .attention(agent, _): return agent.id
        }
    }
}

public struct ApprovalQueue {
    private struct TimedPermission {
        let request: PermissionRequest
        let arrival: Date
    }

    private var permissions: [TimedPermission] = []
    private var attention: [Pending] = []
    private var selection: UUID?

    public init() {}

    public mutating func add(_ item: Pending) {
        add(item, at: Date())
    }

    public mutating func add(_ item: Pending, at arrival: Date) {
        guard !permissions.contains(where: { $0.request.id == item.id }),
              !attention.contains(where: { $0.id == item.id })
        else { return }

        guard case let .permission(request) = item else {
            attention.append(item)
            return
        }

        let incoming = TimedPermission(request: request, arrival: arrival)
        switch request.source {
        case .hook:
            let matches = permissions.indices.filter { index in
                let existing = permissions[index]
                guard case .terminal = existing.request.source else { return false }
                return Self.matches(existing, incoming)
            }
            if let first = matches.first {
                if matches.contains(where: { permissions[$0].request.id == selection }) {
                    selection = request.id
                }
                for index in matches.dropFirst().reversed() {
                    permissions.remove(at: index)
                }
                permissions[first] = incoming
                return
            }
        case let .terminal(handle, _):
            let sameTerminal = permissions.firstIndex {
                guard case let .terminal(existingHandle, _) = $0.request.source else { return false }
                return existingHandle == handle
            }
            if permissions.contains(where: {
                guard case .hook = $0.request.source else { return false }
                return Self.matches($0, incoming)
            }) {
                if let sameTerminal { remove(id: permissions[sameTerminal].request.id) }
                return
            }
            if let sameTerminal {
                let existing = permissions[sameTerminal]
                guard existing.request.summary != request.summary, arrival >= existing.arrival else { return }
                if selection == existing.request.id { selection = request.id }
                permissions[sameTerminal] = incoming
                return
            }
        }

        if permissions.isEmpty { selection = nil }
        permissions.append(incoming)
    }

    private static func matches(_ existing: TimedPermission, _ incoming: TimedPermission) -> Bool {
        guard existing.request.provider == incoming.request.provider,
              abs(incoming.arrival.timeIntervalSince(existing.arrival)) <= 3
        else { return false }

        let samePane = existing.request.paneKey.map { $0 == incoming.request.paneKey } ?? false
        return samePane || existing.request.sessionID == incoming.request.sessionID
    }

    public mutating func remove(id: UUID) {
        permissions.removeAll { $0.request.id == id }
        attention.removeAll { $0.id == id }
        if selection == id { selection = nil }
    }

    /// Removes the attention item for an Orca session. Returns the removed agent.
    @discardableResult
    public mutating func removeAttention(sessionID: String) -> OrcaAgent? {
        guard let index = attention.firstIndex(where: {
            if case let .attention(agent, _) = $0 { return agent.orcaSessionId == sessionID }
            return false
        }), case let .attention(agent, _) = attention[index] else { return nil }
        let id = attention[index].id
        attention.remove(at: index)
        if selection == id { selection = nil }
        return agent
    }

    private var items: [Pending] {
        permissions.map { .permission($0.request) } + attention
    }

    public var current: Pending? {
        let ordered = items
        return ordered.first { $0.id == selection } ?? ordered.first
    }

    public mutating func next() {
        let ordered = items
        guard !ordered.isEmpty else { return }
        let index = ordered.firstIndex { $0.id == selection } ?? 0
        selection = ordered[(index + 1) % ordered.count].id
    }

    public var permissionCount: Int { permissions.count }
    public var attentionCount: Int { attention.count }
}
