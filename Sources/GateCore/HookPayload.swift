import Foundation

public enum Provider: String {
    case claude, codex, cursor, antigravity, grok, droid, other

    /// Claude shows its own prompt while the hook is held, so it can be answered there.
    /// Codex waits for the hook first, and may report "working" with the request open.
    public var canBeAnsweredWhileHookIsHeld: Bool { self == .claude }
}

public struct PermissionRequest {
    public enum Source: Equatable {
        case hook(Provider)
        case terminal(handle: String, environment: String?)
    }

    public let id: UUID
    public let provider: Provider
    public let sessionID: String
    public let cwd: String
    public let tool: String
    public let summary: String
    public let detail: String
    public let source: Source
    public let paneKey: String?
    /// The agent runs with permission prompts turned off.
    public let bypassesPermissions: Bool

    public init(
        id: UUID = UUID(),
        provider: Provider,
        sessionID: String,
        cwd: String,
        tool: String,
        summary: String,
        detail: String,
        source: Source,
        paneKey: String? = nil,
        bypassesPermissions: Bool = false
    ) {
        self.id = id
        self.provider = provider
        self.sessionID = sessionID
        self.cwd = cwd
        self.tool = tool
        self.summary = summary
        self.detail = detail
        self.source = source
        self.paneKey = paneKey
        self.bypassesPermissions = bypassesPermissions
    }
}

public enum HookPayload {
    public static func parseClaude(_ json: Data) -> PermissionRequest? {
        parse(json, provider: .claude)
    }

    public static func parseCodex(_ json: Data) -> PermissionRequest? {
        parse(json, provider: .codex)
    }

    private static func parse(_ json: Data, provider: Provider) -> PermissionRequest? {
        guard let body = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
              body["hook_event_name"] as? String == "PermissionRequest",
              let session = body["session_id"] as? String, !session.isEmpty,
              let tool = body["tool_name"] as? String, !tool.isEmpty,
              tool != "AskUserQuestion", tool != "ExitPlanMode"
        else { return nil }

        let input = body["tool_input"] as? [String: Any] ?? [:]
        let command = input["command"] as? String
            ?? (provider == .codex ? (input["command"] as? [String])?.joined(separator: " ") : nil)
        let summary: String
        let detail: String
        if let command, !command.isEmpty {
            summary = command
            detail = command
        } else if let file = input["file_path"] as? String, !file.isEmpty {
            summary = file
            var lines = [file]
            if let old = input["old_string"] as? String {
                lines.append("Old string: \(old.count) characters")
            }
            if let new = (input["new_string"] ?? input["content"]) as? String {
                lines.append("New string: \(new.count) characters")
            }
            detail = lines.joined(separator: "\n")
        } else {
            summary = input["url"] as? String ?? tool
            detail = (try? JSONSerialization.data(withJSONObject: input, options: [
                .prettyPrinted, .sortedKeys, .withoutEscapingSlashes,
            ])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        }

        return PermissionRequest(
            provider: provider, sessionID: session, cwd: body["cwd"] as? String ?? "",
            tool: tool, summary: summary, detail: detail, source: .hook(provider),
            paneKey: body["pane_key"] as? String,
            bypassesPermissions: body["permission_mode"] as? String == "bypassPermissions"
        )
    }

    public static func claudeDecision(allow: Bool, reason: String?) -> Data {
        decision(allow: allow, reason: reason)
    }

    public static func codexDecision(allow: Bool, reason: String?) -> Data {
        decision(allow: allow, reason: reason)
    }

    private static func decision(allow: Bool, reason: String?) -> Data {
        struct Decision: Encodable {
            let behavior: String
            let message: String?
        }
        struct Output: Encodable {
            let hookEventName = "PermissionRequest"
            let decision: Decision
        }
        struct Response: Encodable {
            let hookSpecificOutput: Output
        }
        let output = Output(decision: Decision(
            behavior: allow ? "allow" : "deny", message: allow ? nil : reason
        ))
        return (try? JSONEncoder().encode(Response(hookSpecificOutput: output))) ?? Data()
    }
}
