import GateCore
import Testing

private func queueWith(_ pending: Pending) -> ApprovalQueue {
    var queue = ApprovalQueue()
    queue.add(pending)
    return queue
}

@Test func everyKeyPassesThroughOnEmptyQueue() {
    let queue = ApprovalQueue()
    for expanded in [false, true] {
        let router = KeyRouter(expanded: expanded)
        for key in Key.allCases {
            #expect(router.route(key, queue: queue) == .passThrough)
        }
        #expect(router.registeredKeys(queue: queue) == [])
    }
}

@Test func optionReturnApprovesCurrentPermissionAndOptionDeleteDeniesIt() {
    let request = permission()
    let queue = queueWith(.permission(request))
    let router = KeyRouter(expanded: false)
    #expect(router.route(.optReturn, queue: queue) == .approve(request.id))
    #expect(router.route(.optDelete, queue: queue) == .deny(request.id))
}

@Test func optionReturnOpensAttentionAndOptionDeleteDismissesIt() {
    let agent = attentionAgent()
    let queue = queueWith(.attention(agent, prompt: "Which database?"))
    let router = KeyRouter(expanded: false)
    #expect(router.route(.optReturn, queue: queue) == .openThread("orca-thread-1"))
    #expect(router.route(.optDelete, queue: queue) == .dismiss("orca-thread-1"))
    #expect(router.registeredKeys(queue: queue).contains(.optDelete))
}

@Test func collapsedEscapePassesThroughWithPendingPermission() {
    let queue = queueWith(.permission(permission()))
    #expect(queue.permissionCount == 1)
    let router = KeyRouter(expanded: false)
    #expect(router.route(.escape, queue: queue) == .passThrough)
    #expect(!router.registeredKeys(queue: queue).contains(.escape))
}

@Test func expandedEscapeDeniesCurrentPermissionAndIsRegistered() {
    let request = permission()
    let queue = queueWith(.permission(request))
    let router = KeyRouter(expanded: true)
    #expect(router.route(.escape, queue: queue) == .deny(request.id))
    #expect(router.registeredKeys(queue: queue).contains(.escape))
}

@Test func expandedEscapePassesThroughOnAttentionEvenWithPermissionInQueue() {
    var queue = queueWith(.permission(permission()))
    queue.add(.attention(attentionAgent(), prompt: "Which database?"))
    queue.next()
    guard case .attention? = queue.current else {
        Issue.record("Expected attention to be current after cycling")
        return
    }
    let router = KeyRouter(expanded: true)
    #expect(router.route(.escape, queue: queue) == .passThrough)
    #expect(!router.registeredKeys(queue: queue).contains(.escape))
}

@Test func navigationKeysExpandCollapseAndCycle() {
    let queue = queueWith(.permission(permission()))
    let collapsed = KeyRouter(expanded: false)
    let expanded = KeyRouter(expanded: true)
    #expect(collapsed.route(.optDown, queue: queue) == .expand)
    #expect(expanded.route(.optUp, queue: queue) == .collapse)
    #expect(collapsed.route(.optTab, queue: queue) == .next)
    #expect(collapsed.registeredKeys(queue: queue) == [
        .optReturn, .optDelete, .optTab, .optDown, .optUp, .optO,
    ])
}

@Test func optionOOpensHookSession() {
    let queue = queueWith(.permission(permission(sessionID: "hook-session")))
    #expect(KeyRouter(expanded: false).route(.optO, queue: queue) == .openThread("hook-session"))
}

@Test func optionOOpensTerminalHandle() {
    let request = permission(
        sessionID: "hook-session", source: .terminal(handle: "terminal-42", environment: "remote")
    )
    let queue = queueWith(.permission(request))
    #expect(KeyRouter(expanded: false).route(.optO, queue: queue) == .openThread("terminal-42"))
}

@Test func optionOOpensAttentionThread() {
    let queue = queueWith(.attention(attentionAgent(), prompt: "Which database?"))
    #expect(KeyRouter(expanded: true).route(.optO, queue: queue) == .openThread("orca-thread-1"))
}
