import Foundation
import GateCore
import Testing

private func read(_ entries: String, ok: Bool = true) -> Data {
    Data(#"{"ok":\#(ok),"result":{"agent":"cursor","entries":[\#(entries)]}}"#.utf8)
}

@Test func findsThePendingApprovalCommandWithoutItsBackticks() {
    let json = read("""
    {"kind":"tool","name":"`hermes doctor`","state":"running"},
    {"kind":"approval","text":"`hermes update --check 2>&1; hermes doctor | tail -80`","pending":true}
    """)
    #expect(OrcaDetails.pendingApproval(json) == "hermes update --check 2>&1; hermes doctor | tail -80")
}

@Test func keepsAPendingApprovalThatIsNotACommandAsItIs() {
    let json = read(#"{"kind":"approval","text":"Fetch https://example.com/releases","pending":true}"#)
    #expect(OrcaDetails.pendingApproval(json) == "Fetch https://example.com/releases")
}

@Test func keepsBackticksInsideTheCommand() {
    let json = read(#"{"kind":"approval","text":"`echo `date``","pending":true}"#)
    #expect(OrcaDetails.pendingApproval(json) == "echo `date`")
}

@Test func takesTheNewestPendingApproval() {
    let json = read("""
    {"kind":"approval","text":"first","pending":true},
    {"kind":"approval","text":"second","pending":true},
    {"kind":"approval","text":"answered","pending":false}
    """)
    #expect(OrcaDetails.pendingApproval(json) == "second")
}

@Test func ignoresAnsweredApprovalsQuestionsAndMessages() {
    let json = read("""
    {"kind":"approval","text":"`rm -rf build`","pending":false},
    {"kind":"approval","text":"`ls`"},
    {"kind":"question","text":"Which database?","pending":true},
    {"kind":"message","role":"assistant","text":"Next I'll check the version."}
    """)
    #expect(OrcaDetails.pendingApproval(json) == nil)
}

@Test func findsNoApprovalInAFailedOrUnreadableReply() {
    let entry = #"{"kind":"approval","text":"ls","pending":true}"#
    #expect(OrcaDetails.pendingApproval(read(entry, ok: false)) == nil)
    #expect(OrcaDetails.pendingApproval(Data("nonsense".utf8)) == nil)
    #expect(OrcaDetails.pendingApproval(read("")) == nil)
}
