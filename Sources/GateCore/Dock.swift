import Foundation

/// Whether the panel is docked to the screen edge as a small tab, and what a new
/// request does to it. Pure state: the app feeds it the pending ids after every
/// queue change. The docked choice lasts for one batch: it is forgotten as soon as
/// the queue empties, so the next request always shows the full card first.
public struct DockState: Equatable {
    public enum Arrival: String, CaseIterable, Sendable {
        /// A new request undocks the panel so it can be answered.
        case expand
        /// A new request only updates the tab's badge; the user expands when ready.
        case stayDocked
    }

    public enum Change: Equatable {
        case none
        /// New requests arrived while docked and the panel stayed docked.
        case arrivedWhileDocked
        /// New requests arrived while docked and undocked the panel.
        case undockedForArrival
        /// The queue emptied while docked, which ends the batch and the docked choice.
        case reset
    }

    public private(set) var docked = false
    public var arrival: Arrival
    private var known: Set<UUID> = []

    public init(arrival: Arrival = .expand) {
        self.arrival = arrival
    }

    /// Docks the panel. Does nothing (and returns false) when nothing is pending
    /// or it is already docked. Call after `sync(pending:)` has seen the queue.
    @discardableResult
    public mutating func dock() -> Bool {
        guard !known.isEmpty, !docked else { return false }
        docked = true
        return true
    }

    /// Undocks the panel. Returns false when it was not docked.
    @discardableResult
    public mutating func undock() -> Bool {
        guard docked else { return false }
        docked = false
        return true
    }

    /// Call after every queue change with the ids now pending. Removals never count
    /// as arrivals; an id not seen in the previous sync does.
    @discardableResult
    public mutating func sync(pending: Set<UUID>) -> Change {
        defer { known = pending }
        if pending.isEmpty {
            let wasDocked = docked
            docked = false
            return wasDocked ? .reset : .none
        }
        guard docked, !pending.subtracting(known).isEmpty else { return .none }
        switch arrival {
        case .expand:
            docked = false
            return .undockedForArrival
        case .stayDocked:
            return .arrivedWhileDocked
        }
    }

    /// Router keys that may be grabbed globally: none while docked, because the user
    /// cannot see the card those keys would approve, deny or dismiss.
    public func allowedKeys(_ keys: Set<Key>) -> Set<Key> {
        docked ? [] : keys
    }
}
