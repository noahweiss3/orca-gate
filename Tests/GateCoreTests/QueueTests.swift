import Foundation
import GateCore
import Testing

func permission(
    _ summary: String = "git status",
    provider: Provider = .claude,
    sessionID: String = "session-1",
    source: PermissionRequest.Source = .hook(.claude),
    paneKey: String? = nil
) -> PermissionRequest {
    PermissionRequest(
        provider: provider, sessionID: sessionID, cwd: "/work", tool: "Bash",
        summary: summary, detail: summary, source: source, paneKey: paneKey
    )
}

func attentionAgent() -> OrcaAgent {
    OrcaAgent(
        orcaSessionId: "orca-thread-1", kind: "chat", provider: .claude, state: "waiting",
        paneKey: "pane-1", title: "Review question"
    )
}

private func currentPermission(_ queue: ApprovalQueue) -> PermissionRequest? {
    guard case let .permission(request)? = queue.current else { return nil }
    return request
}

private func currentAttention(_ queue: ApprovalQueue) -> String? {
    guard case let .attention(_, prompt)? = queue.current else { return nil }
    return prompt
}

@Test func emptyQueueHasZeroCountsAndCyclesSafely() {
    var queue = ApprovalQueue()
    queue.next()
    queue.remove(id: UUID())
    #expect(queue.current == nil)
    #expect(queue.permissionCount == 0)
    #expect(queue.attentionCount == 0)
}

@Test func permissionTakesPriorityOverEarlierAttention() {
    var queue = ApprovalQueue()
    let request = permission()
    queue.add(.attention(attentionAgent(), prompt: "Which database?"))
    queue.add(.permission(request))
    #expect(queue.permissionCount == 1)
    #expect(queue.attentionCount == 1)
    #expect(currentPermission(queue)?.id == request.id)
    queue.remove(id: request.id)
    #expect(queue.permissionCount == 0)
    #expect(currentAttention(queue) == "Which database?")
}

@Test func permissionsCycleInArrivalOrderAndWrapThroughAttention() {
    var queue = ApprovalQueue()
    let first = permission("git status")
    let second = permission("git diff")
    queue.add(.attention(attentionAgent(), prompt: "Which database?"))
    queue.add(.permission(first))
    queue.add(.permission(second))
    #expect(currentPermission(queue)?.id == first.id)
    queue.next()
    #expect(currentPermission(queue)?.id == second.id)
    queue.next()
    #expect(currentAttention(queue) == "Which database?")
    queue.next()
    #expect(currentPermission(queue)?.id == first.id)
}

@Test func removesAnAttentionItemByItsID() {
    var queue = ApprovalQueue()
    let agent = attentionAgent()
    queue.add(.attention(agent, prompt: "Choose a database"))
    #expect(currentAttention(queue) == "Choose a database")
    queue.remove(id: agent.id)
    #expect(queue.attentionCount == 0)
    #expect(queue.current == nil)
}

@Test func duplicateHookIDDoesNotAddAnotherItem() {
    var queue = ApprovalQueue()
    let request = permission()
    queue.add(.permission(request))
    queue.add(.permission(request))
    #expect(queue.permissionCount == 1)
    #expect(currentPermission(queue)?.id == request.id)
}

@Test func identicalTerminalScreenIsDedupedByHandleAndSummary() {
    var queue = ApprovalQueue()
    let source = PermissionRequest.Source.terminal(handle: "terminal-1", environment: "local")
    let first = permission(source: source)
    let duplicate = permission(source: source)
    queue.add(.permission(first))
    queue.add(.permission(duplicate))
    #expect(queue.permissionCount == 1)
    #expect(currentPermission(queue)?.summary == "git status")
    #expect(currentPermission(queue)?.source == source)
}

@Test func newerPromptReplacesOldPromptForSameTerminal() {
    var queue = ApprovalQueue()
    let source = PermissionRequest.Source.terminal(handle: "terminal-1", environment: nil)
    let older = permission("git status", source: source)
    let newer = permission("git diff", source: source)
    queue.add(.permission(older))
    queue.add(.permission(newer))
    #expect(queue.permissionCount == 1)
    #expect(currentPermission(queue)?.id == newer.id)
    #expect(currentPermission(queue)?.summary == "git diff")
    queue.remove(id: older.id)
    #expect(currentPermission(queue)?.id == newer.id)
}

@Test func equalScreensFromDifferentHandlesStaySeparate() {
    var queue = ApprovalQueue()
    let first = permission(source: .terminal(handle: "one", environment: nil))
    let second = permission(source: .terminal(handle: "two", environment: nil))
    queue.add(.permission(first))
    queue.add(.permission(second))
    #expect(queue.permissionCount == 2)
    #expect(currentPermission(queue)?.id == first.id)
    queue.next()
    #expect(currentPermission(queue)?.id == second.id)
}

private let arrival = Date(timeIntervalSince1970: 1_000)

@Test func laterHookReplacesTerminalWithinThreeSecondsByProviderAndSession() {
    var queue = ApprovalQueue()
    let terminal = permission("git status", source: .terminal(handle: "one", environment: nil))
    let hook = permission("git status --short")
    queue.add(.permission(terminal), at: arrival)
    queue.add(.permission(hook), at: arrival.addingTimeInterval(2.999))
    #expect(queue.permissionCount == 1)
    #expect(currentPermission(queue)?.id == hook.id)
    #expect(currentPermission(queue)?.summary == "git status --short")
    #expect(currentPermission(queue)?.source == .hook(.claude))
}

@Test func earlierHookStaysCurrentWhenTerminalMatchesPaneKey() {
    var queue = ApprovalQueue()
    let hook = permission(sessionID: "hook-session", paneKey: "pane-1")
    let terminal = permission(
        sessionID: "terminal-session",
        source: .terminal(handle: "remote:terminal-1", environment: "remote"),
        paneKey: "pane-1"
    )
    queue.add(.permission(hook), at: arrival)
    queue.add(.permission(terminal), at: arrival.addingTimeInterval(1))
    #expect(queue.permissionCount == 1)
    #expect(currentPermission(queue)?.id == hook.id)
}

@Test func hookAndTerminalOutsideThreeSecondWindowStaySeparate() {
    var queue = ApprovalQueue()
    let hook = permission()
    let terminal = permission(source: .terminal(handle: "one", environment: nil))
    queue.add(.permission(hook), at: arrival)
    queue.add(.permission(terminal), at: arrival.addingTimeInterval(3.001))
    #expect(queue.permissionCount == 2)
    #expect(currentPermission(queue)?.id == hook.id)
    queue.next()
    #expect(currentPermission(queue)?.id == terminal.id)
}

@Test func sharedSessionIDAloneDoesNotMergeDifferentProviders() {
    var queue = ApprovalQueue()
    let hook = permission()
    let terminal = permission(provider: .codex, source: .terminal(handle: "one", environment: nil))
    queue.add(.permission(hook), at: arrival)
    queue.add(.permission(terminal), at: arrival.addingTimeInterval(1))
    #expect(queue.permissionCount == 2)
}
