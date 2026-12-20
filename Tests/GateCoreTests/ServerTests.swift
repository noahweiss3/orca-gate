import Foundation
import GateCore
import Testing

private let token = "test-router-token"
private let validHeaders = ["X-Orca-Gate-Token": token]

@Test func cloudProviderRoutesAreNotExposed() throws {
    let body = try hookBody()
    #expect(route(method: "POST", path: "/cursor/permission", headers: validHeaders, body: body, token: token) == .notFound)
    #expect(route(method: "POST", path: "/claude/permission/extra", headers: validHeaders, body: body, token: token) == .notFound)
}

@Test func permissionEndpointOnlyAcceptsPost() throws {
    let body = try hookBody()
    #expect(route(method: "GET", path: "/claude/permission", headers: validHeaders, body: body, token: token) == .notFound)
}

@Test func claudePostReturnsProviderAndTool() throws {
    let body = try hookBody(tool: "Bash", input: ["command": "git status"])
    #expect(route(method: "POST", path: "/claude/permission", headers: validHeaders, body: body, token: token) == .permission(.claude, tool: "Bash"))
}

@Test func codexPostReturnsProviderAndTool() throws {
    let body = try hookBody(tool: "apply_patch", input: ["patch": "*** Begin Patch"])
    #expect(route(method: "POST", path: "/codex/permission", headers: validHeaders, body: body, token: token) == .permission(.codex, tool: "apply_patch"))
}

@Test func permissionPostRequiresToken() throws {
    let body = try hookBody()
    for path in ["/claude/permission", "/codex/permission"] {
        #expect(route(method: "POST", path: path, headers: [:], body: body, token: token) == .unauthorized)
    }
}

@Test func wrongTokenDoesNotAllowEitherProvider() throws {
    let body = try hookBody()
    let headers = ["X-Orca-Gate-Token": "incorrect"]
    for path in ["/claude/permission", "/codex/permission"] {
        #expect(route(method: "POST", path: path, headers: headers, body: body, token: token) == .unauthorized)
    }
}

@Test func serverIgnoresQuestionsAndPlanApprovals() throws {
    for tool in ["AskUserQuestion", "ExitPlanMode"] {
        let body = try hookBody(tool: tool)
        for path in ["/claude/permission", "/codex/permission"] {
            #expect(route(method: "POST", path: path, headers: validHeaders, body: body, token: token) == .ignored)
        }
    }
}

@Test func malformedPermissionPostIsIgnored() {
    let body = Data("{".utf8)
    #expect(route(method: "POST", path: "/claude/permission", headers: validHeaders, body: body, token: token) == .ignored)
}
