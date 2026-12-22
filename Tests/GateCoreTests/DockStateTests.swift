import Foundation
import GateCore
import Testing

@Test func dockNeedsSomethingPending() {
    var dock = DockState()
    #expect(dock.dock() == false)
    #expect(!dock.docked)
    dock.sync(pending: [])
    #expect(dock.dock() == false)
    dock.sync(pending: [UUID()])
    #expect(dock.dock() == true)
    #expect(dock.docked)
    #expect(dock.dock() == false)
}

@Test func undockOnlyWhenDocked() {
    var dock = DockState()
    #expect(dock.undock() == false)
    dock.sync(pending: [UUID()])
    dock.dock()
    #expect(dock.undock() == true)
    #expect(!dock.docked)
}

@Test func dockedStateGrabsNoRouterKeys() {
    var queue = ApprovalQueue()
    queue.add(.permission(permission()))
    queue.add(.attention(attentionAgent(), prompt: "Which database?"))
    var dock = DockState()
    for expanded in [false, true] {
        let keys = KeyRouter(expanded: expanded).registeredKeys(queue: queue)
        #expect(!keys.isEmpty)
        #expect(dock.allowedKeys(keys) == keys)
    }
    dock.sync(pending: [UUID()])
    dock.dock()
    for expanded in [false, true] {
        let keys = KeyRouter(expanded: expanded).registeredKeys(queue: queue)
        #expect(dock.allowedKeys(keys) == [])
    }
    #expect(dock.allowedKeys(Set(Key.allCases)) == [])
}

@Test func newRequestUndocksWithExpandBehavior() {
    let first = UUID()
    var dock = DockState(arrival: .expand)
    dock.sync(pending: [first])
    dock.dock()
    #expect(dock.sync(pending: [first]) == .none)
    #expect(dock.docked)
    #expect(dock.sync(pending: [first, UUID()]) == .undockedForArrival)
    #expect(!dock.docked)
}

@Test func newRequestStaysDockedWithStayDockedBehavior() {
    let first = UUID()
    var dock = DockState(arrival: .stayDocked)
    dock.sync(pending: [first])
    dock.dock()
    #expect(dock.sync(pending: [first, UUID()]) == .arrivedWhileDocked)
    #expect(dock.docked)
}

@Test func replacedRequestCountsAsArrival() {
    let first = UUID()
    var dock = DockState(arrival: .stayDocked)
    dock.sync(pending: [first])
    dock.dock()
    #expect(dock.sync(pending: [UUID()]) == .arrivedWhileDocked)
}

@Test func removalWhileDockedIsNotAnArrival() {
    let first = UUID()
    let second = UUID()
    var dock = DockState(arrival: .expand)
    dock.sync(pending: [first, second])
    dock.dock()
    #expect(dock.sync(pending: [first]) == .none)
    #expect(dock.docked)
}

@Test func emptyQueueForgetsTheDockedChoice() {
    var dock = DockState(arrival: .stayDocked)
    dock.sync(pending: [UUID()])
    dock.dock()
    #expect(dock.sync(pending: []) == .reset)
    #expect(!dock.docked)
    // The next batch starts undocked, even with "stay docked".
    #expect(dock.sync(pending: [UUID()]) == .none)
    #expect(!dock.docked)
}

@Test func arrivalsWhileUndockedChangeNothing() {
    var dock = DockState(arrival: .expand)
    #expect(dock.sync(pending: [UUID()]) == .none)
    #expect(dock.sync(pending: [UUID(), UUID()]) == .none)
    #expect(dock.sync(pending: []) == .none)
    #expect(!dock.docked)
}

@Test func changingArrivalBehaviorAppliesToTheNextArrival() {
    let first = UUID()
    var dock = DockState(arrival: .stayDocked)
    dock.sync(pending: [first])
    dock.dock()
    dock.arrival = .expand
    #expect(dock.sync(pending: [first, UUID()]) == .undockedForArrival)
}
