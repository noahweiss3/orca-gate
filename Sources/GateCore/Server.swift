import Foundation

public enum RouteResult: Equatable {
    case permission(Provider, tool: String)
    case unauthorized
    case notFound
    case ignored
}

public func route(
    method: String,
    path: String,
    headers: [String: String],
    body: Data,
    token: String
) -> RouteResult {
    guard method == "POST" else { return .notFound }
    let parse: (Data) -> PermissionRequest?
    switch path {
    case "/claude/permission": parse = HookPayload.parseClaude
    case "/codex/permission": parse = HookPayload.parseCodex
    default: return .notFound
    }

    let credentials = headers.filter { $0.key.caseInsensitiveCompare("X-Orca-Gate-Token") == .orderedSame }
    guard !token.isEmpty, credentials.count == 1, credentials.first?.value == token else {
        return .unauthorized
    }
    guard let request = parse(body) else { return .ignored }
    return .permission(request.provider, tool: request.tool)
}
