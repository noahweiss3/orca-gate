import Foundation
import GateCore
import Testing

func fixtureURL(_ name: String, extension fileExtension: String) throws -> URL {
    try #require(Bundle.module.url(forResource: name, withExtension: fileExtension, subdirectory: "Fixtures"))
}

private func classifyFixture(_ name: String) throws -> ScreenPrompt {
    let url = try fixtureURL(name, extension: "txt")
    return ScreenClassifier.classify(try String(contentsOf: url, encoding: .utf8))
}

@Test func claudeBashUsesBoxedCommandAndExplicitEscape() throws {
    #expect(try classifyFixture("claude-bash") == .permission(
        summary: "npm test", approve: .enter, deny: .escape
    ))
}

@Test func claudeEditUsesFileLineAndNumberedDenial() throws {
    #expect(try classifyFixture("claude-edit") == .permission(
        summary: "foo.ts", approve: .enter, deny: .text("3")
    ))
}

@Test func codexUsesDollarCommandAndHighlightedAllow() throws {
    #expect(try classifyFixture("codex") == .permission(
        summary: "git status", approve: .enter, deny: .escape
    ))
}

@Test func cursorUsesInlineHotkeys() throws {
    #expect(try classifyFixture("cursor") == .permission(
        summary: "npm install", approve: .text("y"), deny: .text("n")
    ))
}

@Test func antigravityUsesAllowOnceAndFallsBackToEscape() throws {
    #expect(try classifyFixture("antigravity") == .permission(
        summary: "Allow tool call: run_shell_command(ls)?", approve: .enter, deny: .escape
    ))
}

@Test func claudeMultiChoiceIsAQuestion() throws {
    #expect(try classifyFixture("ask-user") == .question("Which database should the project use?"))
}

@Test func planApprovalIsAQuestionEvenWithYesAndNo() throws {
    #expect(try classifyFixture("plan") == .question("Would you like to proceed with this plan?"))
}

@Test func idlePaneHasNoPrompt() throws {
    #expect(try classifyFixture("idle") == .none)
}

@Test func plainAllowWinsOverHighlightedPersistentAllow() {
    let screen = """
        Do you approve this command?
        ❯ 1. Yes, and don't ask again
          2. Yes (y)
          3. No (n)
        """
    #expect(ScreenClassifier.classify(screen) == .permission(
        summary: "Do you approve this command?", approve: .text("y"), deny: .text("n")
    ))
}

@Test func unhighlightedAllowUsesItsNumber() {
    let screen = """
        Apply this patch?
        ▌ 1. Reject
          2. ACCEPT
        """
    #expect(ScreenClassifier.classify(screen) == .permission(
        summary: "Apply this patch?", approve: .text("2"), deny: .text("1")
    ))
}

@Test func unhighlightedUnnumberedAllowDoesNotGuess() {
    let screen = """
        Execute this command?
        > Cancel
          Allow
        """
    #expect(ScreenClassifier.classify(screen) == .question("Execute this command?"))
}

@Test func shorthandYesNoUsesBothHotkeys() {
    let screen = "Write to config.toml? (y)es/(n)o"
    #expect(ScreenClassifier.classify(screen) == .permission(
        summary: "Write to config.toml?", approve: .text("y"), deny: .text("n")
    ))
}

@Test func yesNoWithoutPermissionQuestionRemainsAQuestion() {
    let screen = """
        Is dark mode your preference?
        › 1. Yes
          2. No
        """
    #expect(ScreenClassifier.classify(screen) == .question("Is dark mode your preference?"))
}

@Test func permissionQuestionWithoutMenuIsNotActionable() {
    #expect(ScreenClassifier.classify("Allow this tool?\nThinking…") == .none)
}
