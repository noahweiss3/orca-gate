import Foundation
import GateCore
import Testing

private let arrival = Date(timeIntervalSince1970: 1_000_000)

private func candidate(
    _ key: String, provider: Provider = .claude, needsPerson: Bool = true,
    path: String? = nil, paneKey: String? = nil, since: Date? = arrival
) -> HeadlessRule.Candidate {
    HeadlessRule.Candidate(
        key: key, provider: provider, needsPerson: needsPerson,
        worktreePath: path, paneKey: paneKey, needsSince: since
    )
}

@Test func cwdMismatchHasNoOwner() {
    let owner = HeadlessRule.owner(
        provider: .claude, cwd: "/tmp/nowhere", paneKey: nil, arrival: arrival,
        candidates: [candidate("a", path: "/Users/me/repos/app"), candidate("b", path: nil)]
    )
    #expect(owner == nil)
}

@Test func cwdPrefixMatchOwnsInEitherDirection() {
    let deeper = HeadlessRule.owner(
        provider: .claude, cwd: "/Users/me/repos/app/Sources", paneKey: nil, arrival: arrival,
        candidates: [candidate("other", path: "/Users/me/repos/other"), candidate("app", path: "/Users/me/repos/app")]
    )
    #expect(deeper == "app")
    let shallower = HeadlessRule.owner(
        provider: .claude, cwd: "/Users/me/repos", paneKey: nil, arrival: arrival,
        candidates: [candidate("app", path: "/Users/me/repos/app")]
    )
    #expect(shallower == "app")
    let siblingPrefix = HeadlessRule.owner(
        provider: .claude, cwd: "/Users/me/repos/app2", paneKey: nil, arrival: arrival,
        candidates: [candidate("app", path: "/Users/me/repos/app")]
    )
    #expect(siblingPrefix == nil)
}

@Test func cwdWithPaneKeyMatchOwns() {
    let owner = HeadlessRule.owner(
        provider: .claude, cwd: "/tmp/nowhere", paneKey: "tab:leaf", arrival: arrival,
        candidates: [candidate("pane", path: "/Users/me/repos/app", paneKey: "tab:leaf")]
    )
    #expect(owner == "pane")
}

@Test func emptyCwdOwnedByNewlyBlockedAgentOfSameProvider() {
    let owner = HeadlessRule.owner(
        provider: .claude, cwd: "", paneKey: nil, arrival: arrival,
        candidates: [
            candidate("codex", provider: .codex, since: arrival.addingTimeInterval(1)),
            candidate("idle", needsPerson: false, since: arrival),
            candidate("new", since: arrival.addingTimeInterval(2)),
        ]
    )
    #expect(owner == "new")
}

@Test func emptyCwdIgnoresAgentBlockedBeforeWindow() {
    let owner = HeadlessRule.owner(
        provider: .claude, cwd: "", paneKey: nil, arrival: arrival,
        candidates: [candidate("old", since: arrival.addingTimeInterval(-(HeadlessRule.window + 5)))]
    )
    #expect(owner == nil)
}
