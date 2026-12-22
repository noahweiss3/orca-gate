import GateCore
import Testing

/// Codex keeps working while an approval is still open and shows its own prompt only
/// after the hook returns, so "no longer waiting" does not mean the person answered.
@Test func onlyClaudeCanBeAnsweredInOrcaWhileItsHookIsHeld() {
    #expect(Provider.claude.canBeAnsweredWhileHookIsHeld)
    #expect(!Provider.codex.canBeAnsweredWhileHookIsHeld)
}
