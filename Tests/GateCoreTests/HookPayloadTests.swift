import Foundation
import GateCore
import Testing

func hookBody(
    event: String = "PermissionRequest",
    tool: String = "Bash",
    input: [String: Any] = [:],
    sessionID: String? = "session-1"
) throws -> Data {
    var body: [String: Any] = [
        "cwd": "/work/repo",
        "hook_event_name": event,
        "tool_name": tool,
        "tool_input": input,
    ]
    body["session_id"] = sessionID
    return try JSONSerialization.data(withJSONObject: body)
}

@Test func claudeCommandWinsOverFileAndURL() throws {
    let body = try hookBody(input: [
        "command": "npm test && npm run lint",
        "file_path": "/work/repo/example",
        "url": "https://example.com/",
    ])
    let request = try #require(HookPayload.parseClaude(body))
    #expect(request.provider == .claude)
    #expect(request.sessionID == "session-1")
    #expect(request.cwd == "/work/repo")
    #expect(request.tool == "Bash")
    #expect(request.summary == "npm test && npm run lint")
    #expect(request.detail == "npm test && npm run lint")
    #expect(request.source == .hook(.claude))
}

@Test func claudeFileWinsOverURL() throws {
    let body = try hookBody(tool: "Read", input: [
        "file_path": "/work/repo/foo.ts", "url": "https://example.com/",
    ])
    let request = try #require(HookPayload.parseClaude(body))
    #expect(request.summary == "/work/repo/foo.ts")
    #expect(request.detail == "/work/repo/foo.ts")
}

@Test func claudeEditReportsBothStringLengths() throws {
    let body = try hookBody(tool: "Edit", input: [
        "file_path": "/work/repo/foo.ts", "old_string": "abc", "new_string": "updated",
    ])
    let request = try #require(HookPayload.parseClaude(body))
    #expect(request.summary == "/work/repo/foo.ts")
    #expect(request.detail == "/work/repo/foo.ts\nOld string: 3 characters\nNew string: 7 characters")
}

@Test func claudeWriteReportsContentLength() throws {
    let body = try hookBody(tool: "Write", input: [
        "file_path": "/work/repo/new.txt", "content": "hello\n",
    ])
    let request = try #require(HookPayload.parseClaude(body))
    #expect(request.summary == "/work/repo/new.txt")
    #expect(request.detail == "/work/repo/new.txt\nNew string: 6 characters")
}

@Test func claudeURLSummaryUsesPrettyToolInputForDetail() throws {
    let input = ["url": "https://example.com/"]
    let body = try hookBody(tool: "WebFetch", input: input)
    let request = try #require(HookPayload.parseClaude(body))
    #expect(request.summary == "https://example.com/")
    #expect(request.detail.hasPrefix("{\n"))
    #expect(request.detail.hasSuffix("\n}"))
    #expect(try jsonObject(Data(request.detail.utf8)) == input as NSDictionary)
}

@Test func claudeToolNameIsFallbackSummary() throws {
    let body = try hookBody(tool: "Glob", input: ["pattern": "**/*.swift"])
    let request = try #require(HookPayload.parseClaude(body))
    #expect(request.summary == "Glob")
    #expect(try jsonObject(Data(request.detail.utf8)) == ["pattern": "**/*.swift"] as NSDictionary)
}

@Test func codexJoinsCommandArgumentsInOrder() throws {
    let body = try hookBody(tool: "shell", input: ["command": ["git", "status", "--short"]])
    let request = try #require(HookPayload.parseCodex(body))
    #expect(request.provider == .codex)
    #expect(request.source == .hook(.codex))
    #expect(request.sessionID == "session-1")
    #expect(request.cwd == "/work/repo")
    #expect(request.tool == "shell")
    #expect(request.summary == "git status --short")
    #expect(request.detail == "git status --short")
}

@Test func codexKeepsStringCommandVerbatim() throws {
    let body = try hookBody(tool: "shell", input: ["command": "printf 'a b'"])
    let request = try #require(HookPayload.parseCodex(body))
    #expect(request.summary == "printf 'a b'")
    #expect(request.detail == "printf 'a b'")
}

@Test func codexPatchFallsBackToToolName() throws {
    let input = ["patch": "*** Begin Patch\n*** End Patch"]
    let body = try hookBody(tool: "apply_patch", input: input)
    let request = try #require(HookPayload.parseCodex(body))
    #expect(request.summary == "apply_patch")
    #expect(try jsonObject(Data(request.detail.utf8)) == input as NSDictionary)
}

@Test func hookParsersRejectNonPermissionEvents() throws {
    let body = try hookBody(event: "PreToolUse")
    #expect(HookPayload.parseClaude(body) == nil)
    #expect(HookPayload.parseCodex(body) == nil)
}

@Test func hookParsersRejectMissingSessionAndMalformedJSON() throws {
    let missingSession = try hookBody(sessionID: nil)
    let malformed = Data("{".utf8)
    #expect(HookPayload.parseClaude(missingSession) == nil)
    #expect(HookPayload.parseCodex(missingSession) == nil)
    #expect(HookPayload.parseClaude(malformed) == nil)
    #expect(HookPayload.parseCodex(malformed) == nil)
}

@Test func hookParsersRejectQuestions() throws {
    let body = try hookBody(tool: "AskUserQuestion")
    #expect(HookPayload.parseClaude(body) == nil)
    #expect(HookPayload.parseCodex(body) == nil)
}

@Test func hookParsersRejectPlanApprovals() throws {
    let body = try hookBody(tool: "ExitPlanMode")
    #expect(HookPayload.parseClaude(body) == nil)
    #expect(HookPayload.parseCodex(body) == nil)
}

func jsonObject(_ data: Data) throws -> NSDictionary {
    try #require(try JSONSerialization.jsonObject(with: data) as? NSDictionary)
}

private func decisionJSON(_ decision: [String: String]) -> NSDictionary {
    ["hookSpecificOutput": [
        "hookEventName": "PermissionRequest",
        "decision": decision,
    ]] as NSDictionary
}

@Test func claudeAllowDecisionHasExactShapeAndOmitsReason() throws {
    let output = HookPayload.claudeDecision(allow: true, reason: "omit")
    #expect(try jsonObject(output) == decisionJSON(["behavior": "allow"]))
}

@Test func claudeDenyDecisionIncludesReason() throws {
    let output = HookPayload.claudeDecision(allow: false, reason: "Use a \"local\" checkout.\nTry again.")
    #expect(try jsonObject(output) == decisionJSON([
        "behavior": "deny", "message": "Use a \"local\" checkout.\nTry again.",
    ]))
}

@Test func claudeDenyDecisionWithoutReasonOmitsMessage() throws {
    let output = HookPayload.claudeDecision(allow: false, reason: nil)
    #expect(try jsonObject(output) == decisionJSON(["behavior": "deny"]))
}

@Test func codexAllowDecisionHasExactShape() throws {
    let output = HookPayload.codexDecision(allow: true, reason: nil)
    #expect(try jsonObject(output) == decisionJSON(["behavior": "allow"]))
}

@Test func codexDenyDecisionIncludesReason() throws {
    let output = HookPayload.codexDecision(allow: false, reason: "Skip this command.")
    #expect(try jsonObject(output) == decisionJSON(["behavior": "deny", "message": "Skip this command."]))
}

@Test func codexDenyDecisionWithoutReasonOmitsMessage() throws {
    let output = HookPayload.codexDecision(allow: false, reason: nil)
    #expect(try jsonObject(output) == decisionJSON(["behavior": "deny"]))
}
