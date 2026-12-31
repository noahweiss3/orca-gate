import Foundation
import GateCore
import Testing

@Test func parsesAgentEnvelopeAndAllMetadata() throws {
    let json = Data("""
        {"id":"list-1","ok":true,"result":{"agents":[{
          "orcaSessionId":"thread-9","kind":"terminal","agent":"claude","state":"blocked",
          "hostId":"host-1","paneKey":"pane-4","title":"Fix tests","workspace":"/work/repo",
          "updatedAt":"2026-12-19T18:22:09Z"
        }]}}
        """.utf8)
    let agents = OrcaAgents.parseAgents(json)
    #expect(agents.count == 1)
    let agent = try #require(agents.first)
    #expect(agent.orcaSessionId == "thread-9")
    #expect(agent.kind == "terminal")
    #expect(agent.provider == .claude)
    #expect(agent.state == "blocked")
    #expect(agent.hostId == "host-1")
    #expect(agent.paneKey == "pane-4")
    #expect(agent.title == "Fix tests")
    #expect(agent.workspace == "/work/repo")
    #expect(agent.updatedAt == "2026-12-19T18:22:09Z")
    #expect(agent.needsPerson)
}

@Test func parsesAgentArrayInResultAndMapsUnknownProviders() {
    let json = Data("""
        {"ok":true,"result":[
          {"orcaSessionId":"1","kind":"chat","agent":"codex","state":"waiting","title":"Codex"},
          {"orcaSessionId":"2","kind":"terminal","agent":"cursor","state":"working","title":"Cursor"},
          {"orcaSessionId":"3","kind":"terminal","agent":"antigravity","state":"done","title":"Antigravity"},
          {"orcaSessionId":"4","kind":"chat","agent":"grok","state":"blocked","title":"Grok"},
          {"orcaSessionId":"5","kind":"chat","agent":"droid","state":"waiting","title":"Droid"},
          {"orcaSessionId":"6","kind":"chat","agent":"future-agent","state":"done","title":"Unknown"}
        ]}
        """.utf8)
    let agents = OrcaAgents.parseAgents(json)
    #expect(agents.map(\.provider) == [.codex, .cursor, .antigravity, .grok, .droid, .other])
    #expect(agents.map(\.needsPerson) == [true, false, false, true, true, false])
    #expect(agents.map(\.orcaSessionId) == ["1", "2", "3", "4", "5", "6"])
}

@Test func onlyBlockedOrWaitingAgentsNeedAReply() {
    let states = ["blocked", "waiting", "working", "done"]
    let agents = states.map {
        OrcaAgent(orcaSessionId: $0, kind: "chat", provider: .codex, state: $0, title: $0)
    }
    #expect(agents.map(\.needsPerson) == [true, true, false, false])
}

@Test func parsesTerminalEnvelopeAndAllMetadata() throws {
    let json = Data("""
        {"result":{"terminals":[{
          "handle":"terminal-1","title":"Build","agentIdentity":"codex","preview":"git status",
          "executionHostId":"remote-3","worktreePath":"/work/tree","writable":true
        }]}}
        """.utf8)
    let terminals = OrcaAgents.parseTerminals(json)
    #expect(terminals.count == 1)
    let terminal = try #require(terminals.first)
    #expect(terminal.handle == "terminal-1")
    #expect(terminal.title == "Build")
    #expect(terminal.agentIdentity == "codex")
    #expect(terminal.preview == "git status")
    #expect(terminal.executionHostId == "remote-3")
    #expect(terminal.worktreePath == "/work/tree")
    #expect(terminal.writable)
}

@Test func parsesBareTerminalArrayIncludingReadOnlyPane() {
    let json = Data("""
        [
          {"handle":"first","title":"Read only","writable":false},
          {"handle":"second","title":"Writable","writable":true}
        ]
        """.utf8)
    let terminals = OrcaAgents.parseTerminals(json)
    #expect(terminals.map(\.handle) == ["first", "second"])
    #expect(terminals.map(\.writable) == [false, true])
}

@Test func malformedOrcaJSONReturnsEmptyLists() {
    let json = Data("{".utf8)
    #expect(OrcaAgents.parseAgents(json).isEmpty)
    #expect(OrcaAgents.parseTerminals(json).isEmpty)
}

@Test func parsesWorktreeSelectorForAgentRecords() {
    let json = Data("""
        {"ok":true,"result":{"agents":[
          {"orcaSessionId":"1","kind":"chat","agent":"claude","state":"waiting","title":"Repo chat",
           "worktreeId":"repo-1::/Users/me/repos/app"},
          {"orcaSessionId":"2","kind":"chat","agent":"codex","state":"waiting","title":"Folder chat",
           "worktreeId":"folder:abc123"},
          {"orcaSessionId":"3","kind":"chat","agent":"codex","state":"waiting","title":"Prefixed",
           "worktreeId":"id:repo-2::/Users/me/repos/other"},
          {"orcaSessionId":"4","kind":"chat","agent":"codex","state":"waiting","title":"No worktree"}
        ]}}
        """.utf8)
    let records = OrcaDetails.parseAgentRecords(json)
    #expect(records.map(\.worktreeSelector) == [
        "id:repo-1::/Users/me/repos/app",
        nil,
        "id:repo-2::/Users/me/repos/other",
        nil,
    ])
    let pathOnly = OrcaAgentRecord(
        agent: OrcaAgent(orcaSessionId: "5", kind: "chat", provider: .claude, state: "waiting", title: "Path"),
        key: "5", worktreePath: "/Users/me/repos/fallback", repo: nil, lastMessage: nil
    )
    #expect(pathOnly.worktreeSelector == "path:/Users/me/repos/fallback")
}

@Test func parsesChatTranscriptFromAgentReadJSON() {
    let json = Data("""
        {"ok":true,"result":{"entries":[
          {"kind":"message","role":"user","text":"First question"},
          {"kind":"tool","name":"Bash","state":"completed"},
          {"kind":"message","role":"assistant","text":"Here is what I found."},
          {"kind":"tool","name":"AskUserQuestion","state":"failed"},
          {"kind":"question","text":"Which VM should I use?"}
        ]}}
        """.utf8)
    #expect(OrcaDetails.parseChatTranscript(json) == "Assistant: Here is what I found.\n\nQuestion: Which VM should I use?")

    let toolsOnly = Data("""
        {"ok":true,"result":{"entries":[{"kind":"tool","name":"Bash","state":"completed"}]}}
        """.utf8)
    #expect(OrcaDetails.parseChatTranscript(toolsOnly) == nil)
    #expect(OrcaDetails.parseChatTranscript(Data("{".utf8)) == nil)
}
