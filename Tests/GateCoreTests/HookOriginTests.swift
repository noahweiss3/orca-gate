import Foundation
import GateCore
import Testing

private let exec = "/Applications/Orca.app/Contents/MacOS/orca-provider-exec"
private let claude = "/Users/me/.local/bin/claude"
private let scratch = "--add-dir=/Users/me/Library/Application Support/orca/chat-scratch/4941fb8740aaf0805f5113751ce4e09a --x"
private let pane = "structured-agent-session-08d6396a:4941fb87-40aa-4080-af51-13751ce4e09a"

private let table = HookOrigin.parseProcesses("""
    1     0 /sbin/launchd
  100     1 /Applications/Orca.app/Contents/MacOS/Orca
  200   100 \(exec) --cli-input-fd7 -- \(claude) --output-format stream-json \(scratch)
  201   200 \(claude) --output-format stream-json \(scratch)
  202   201 \(exec) --cli-input-fd7 -- \(claude) --output-format stream-json \(scratch)
  300   201 /bin/zsh -c tierroute leg
  301   300 \(claude) -p --model x
  400   100 \(exec) -- /opt/homebrew/bin/codex app-server
  401   400 /opt/homebrew/bin/codex app-server
  402   401 /bin/sh -c curl
  403   402 /usr/bin/curl -s
  500     1 /bin/zsh
  501   500 claude
""")

@Test func requestFromChatProcessIsAnOrcaChatWithItsScratchID() {
    #expect(HookOrigin.of(pid: 201, in: table) == .orcaChat(scratchID: "4941fb8740aaf0805f5113751ce4e09a"))
}

@Test func headlessRunStartedInsideAChatIsNotThatChat() {
    #expect(HookOrigin.of(pid: 301, in: table) == .other)
}

@Test func codexCurlHookResolvesToItsChatWithoutScratchID() {
    #expect(HookOrigin.of(pid: 403, in: table) == .orcaChat(scratchID: nil))
}

@Test func terminalAndUnknownProcessesAreNotChats() {
    #expect(HookOrigin.of(pid: 501, in: table) == .other)
    #expect(HookOrigin.of(pid: 999, in: table) == .other)
}

@Test func processCyclesTerminate() {
    let loop = HookOrigin.parseProcesses("10 11 /bin/sh\n11 10 /bin/sh")
    #expect(HookOrigin.of(pid: 10, in: loop) == .other)
}

@Test func scratchIDMatchesOnlyItsOwnPane() {
    #expect(HookOrigin.scratchID("4941fb8740aaf0805f5113751ce4e09a", matchesPaneKey: pane))
    #expect(HookOrigin.scratchID("686b1105893f8c2c79d6b96984b9cab9", matchesPaneKey: "s:686b1105-893f-4c2c-a9d6-b96984b9cab9"))
    #expect(!HookOrigin.scratchID("686b1105893f8c2c79d6b96984b9cab9", matchesPaneKey: pane))
    #expect(!HookOrigin.scratchID("", matchesPaneKey: ""))
}

@Test func hookPayloadReportsBypassMode() throws {
    func parse(_ mode: String?) throws -> PermissionRequest {
        var body: [String: Any] = [
            "hook_event_name": "PermissionRequest", "session_id": "s", "tool_name": "Bash",
            "tool_input": ["command": "ls"],
        ]
        body["permission_mode"] = mode
        return try #require(HookPayload.parseClaude(JSONSerialization.data(withJSONObject: body)))
    }
    #expect(try parse("bypassPermissions").bypassesPermissions)
    #expect(try !parse("default").bypassesPermissions)
    #expect(try !parse(nil).bypassesPermissions)
}

@Test func messagesCutOffByOrcaEndWithAnEllipsis() {
    let cut = String(repeating: "a", count: 200)
    #expect(OrcaDetails.markingCutOff(cut) == cut + "…")
    #expect(OrcaDetails.markingCutOff("Short question?") == "Short question?")
    let complete = String(repeating: "a", count: 199) + "."
    #expect(OrcaDetails.markingCutOff(complete) == complete)
}
