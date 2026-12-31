import Foundation
import GateCore
import Testing

@Test func dismissedPromptStaysHiddenAfterRestart() {
    var dismissed = DismissedPrompts()
    dismissed.add(session: "s1", prompt: "Which database?")

    var restored = DismissedPrompts(data: dismissed.data)
    #expect(restored == dismissed)
    let hidden1 = restored.suppresses(session: "s1", prompt: "Which database?")
    #expect(hidden1)
    let hidden2 = restored.suppresses(session: "s2", prompt: "Which database?")
    #expect(!hidden2)
}

@Test func aNewPromptShowsAndForgetsTheOldDismissal() {
    var dismissed = DismissedPrompts()
    dismissed.add(session: "s1", prompt: "Which database?")

    let hidden1 = dismissed.suppresses(session: "s1", prompt: "Which region?")
    #expect(!hidden1)
    let hidden2 = dismissed.suppresses(session: "s1", prompt: "Which database?")
    #expect(!hidden2)
}

@Test func forgettingASessionShowsItsPromptAgain() {
    var dismissed = DismissedPrompts()
    dismissed.add(session: "s1", prompt: "Which database?")
    dismissed.forget(session: "s1")

    #expect(dismissed == DismissedPrompts())
    let hidden1 = dismissed.suppresses(session: "s1", prompt: "Which database?")
    #expect(!hidden1)
}

@Test func savedDismissalsDoNotContainThePromptText() {
    var dismissed = DismissedPrompts()
    dismissed.add(session: "s1", prompt: "the launch code is swordfish")

    #expect(!String(decoding: dismissed.data, as: UTF8.self).contains("swordfish"))
}

@Test func onlyTheNewestDismissalsAreKept() {
    var dismissed = DismissedPrompts()
    let start = Date(timeIntervalSince1970: 1_000)
    for index in 0...DismissedPrompts.limit {
        dismissed.add(session: "s\(index)", prompt: "p", at: start.addingTimeInterval(Double(index)))
    }

    let hidden1 = dismissed.suppresses(session: "s0", prompt: "p")
    #expect(!hidden1)
    let hidden2 = dismissed.suppresses(session: "s1", prompt: "p")
    #expect(hidden2)
    let hidden3 = dismissed.suppresses(session: "s\(DismissedPrompts.limit)", prompt: "p")
    #expect(hidden3)
}

@Test func unreadableSavedDismissalsStartEmpty() {
    #expect(DismissedPrompts(data: nil) == DismissedPrompts())
    #expect(DismissedPrompts(data: Data("nonsense".utf8)) == DismissedPrompts())
}

@Test func readsOrcaUpdatedAtInMillisecondsOrISO8601() {
    let expected = Date(timeIntervalSince1970: 1_797_918_659.658)
    let fromMillis = OrcaDetails.updatedDate("1797918659658")
    #expect(abs((fromMillis ?? .distantPast).timeIntervalSince(expected)) < 0.001)

    #expect(OrcaDetails.updatedDate("2026-12-19T18:22:09Z") == Date(timeIntervalSince1970: 1_797_704_529))
    let fractional = OrcaDetails.updatedDate("2026-12-19T18:22:09.500Z")
    #expect(abs((fractional ?? .distantPast).timeIntervalSince1970 - 1_797_704_529.5) < 0.001)

    #expect(OrcaDetails.updatedDate(nil) == nil)
    #expect(OrcaDetails.updatedDate("") == nil)
    #expect(OrcaDetails.updatedDate("soon") == nil)
    #expect(OrcaDetails.updatedDate("0") == nil)
}
