import Foundation

/// Extra fields from `orca agent list --json` that `OrcaAgent` does not carry.
public struct OrcaAgentRecord {
    public let agent: OrcaAgent
    /// Stable identity for the agent across polls (paneKey, else orcaSessionId).
    public let key: String
    public let worktreeId: String?
    public let worktreePath: String?
    public let repo: String?
    public let lastMessage: String?

    public init(
        agent: OrcaAgent, key: String, worktreeId: String? = nil, worktreePath: String?,
        repo: String?, lastMessage: String?
    ) {
        self.agent = agent
        self.key = key
        self.worktreeId = worktreeId
        self.worktreePath = worktreePath
        self.repo = repo
        self.lastMessage = lastMessage
    }

    /// CLI selector for `orca worktree activate --worktree`, or nil for unsupported shapes (such as folder workspaces).
    public var worktreeSelector: String? {
        if let worktreeId, !worktreeId.isEmpty {
            if worktreeId.hasPrefix("folder:") { return nil }
            if worktreeId.hasPrefix("id:") { return worktreeId }
            if worktreeId.contains("::") { return "id:\(worktreeId)" }
        }
        if let worktreePath, !worktreePath.isEmpty { return "path:\(worktreePath)" }
        return nil
    }
}

public struct OrcaEnvironment: Equatable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public enum OrcaDetails {
    /// Parses agents like `OrcaAgents.parseAgents`, but also keeps terminal agents
    /// that have not reported an orcaSessionId yet (their paneKey stands in) and
    /// exposes the worktree path, which Orca encodes as `<repo-id>::<path>`.
    public static func parseAgentRecords(_ json: Data) -> [OrcaAgentRecord] {
        records(json, key: "agents").compactMap { record in
            guard let kind = record["kind"] as? String,
                  let state = record["state"] as? String
            else { return nil }
            let paneKey = (record["paneKey"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let session = (record["orcaSessionId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            guard let key = paneKey ?? session else { return nil }

            let updatedAt: String? = (record["updatedAt"] as? String)
                ?? (record["updatedAt"] as? NSNumber).map { $0.stringValue }
            let agent = OrcaAgent(
                orcaSessionId: session ?? key, kind: kind,
                provider: Provider(rawValue: record["agent"] as? String ?? "") ?? .other,
                state: state, hostId: record["hostId"] as? String, paneKey: paneKey,
                title: record["title"] as? String ?? "",
                workspace: record["workspace"] as? String, updatedAt: updatedAt
            )
            let rawWorktreeId = (record["worktreeId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return OrcaAgentRecord(
                agent: agent, key: key,
                worktreeId: rawWorktreeId,
                worktreePath: worktreePath(fromWorktreeId: rawWorktreeId),
                repo: record["repo"] as? String,
                lastMessage: (record["lastAssistantMessage"] as? String).map(markingCutOff)
            )
        }
    }

    /// When Orca last saw the agent change: milliseconds since 1970, or ISO 8601 text.
    public static func updatedDate(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        if let millis = Double(value) {
            return millis > 0 ? Date(timeIntervalSince1970: millis / 1000) : nil
        }
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions.insert(.withFractionalSeconds)
        return formatter.date(from: value)
    }

    /// Orca cuts some last messages at 200 characters. Marks those with an ellipsis so
    /// a card never reads as if the agent stopped mid-word.
    public static func markingCutOff(_ message: String) -> String {
        guard (199...200).contains(message.count), let last = message.last, !".!?:)`*\"".contains(last)
        else { return message }
        return message + "…"
    }

    public static func worktreePath(fromWorktreeId id: String?) -> String? {
        guard let id, let range = id.range(of: "::") else { return nil }
        let path = String(id[range.upperBound...])
        return path.hasPrefix("/") ? path : nil
    }

    /// Maps terminal handle -> paneKey (`<tabId>:<leafId>`), matching agent paneKeys.
    public static func terminalPaneKeys(_ json: Data) -> [String: String] {
        var keys: [String: String] = [:]
        for record in records(json, key: "terminals") {
            guard let handle = record["handle"] as? String,
                  let tab = record["tabId"] as? String,
                  let leaf = record["leafId"] as? String
            else { continue }
            keys[handle] = "\(tab):\(leaf)"
        }
        return keys
    }

    /// Finds the terminal handle for an agent: paneKey first, then worktree + provider,
    /// then title + provider.
    public static func terminalHandle(
        for agent: OrcaAgent, worktreePath: String?, terminals: [OrcaTerminal], paneKeys: [String: String]
    ) -> String? {
        if let paneKey = agent.paneKey,
           let match = terminals.first(where: { paneKeys[$0.handle] == paneKey }) {
            return match.handle
        }
        let sameProvider = terminals.filter { $0.agentIdentity == agent.provider.rawValue }
        if let worktreePath, !worktreePath.isEmpty {
            let byPath = sameProvider.filter { ($0.worktreePath ?? "") == worktreePath }
            if byPath.count == 1 { return byPath[0].handle }
            if let titled = byPath.first(where: { $0.title == agent.title }) { return titled.handle }
        }
        let byTitle = sameProvider.filter { !agent.title.isEmpty && $0.title == agent.title }
        return byTitle.count == 1 ? byTitle[0].handle : nil
    }

    /// The rendered screen text from `orca terminal read --screen --json`.
    public static func screenText(_ json: Data) -> String? {
        guard let value = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              value["ok"] as? Bool != false
        else { return nil }
        let result = value["result"] as? [String: Any] ?? value
        guard let terminal = result["terminal"] as? [String: Any] else { return nil }
        if let tail = terminal["tail"] as? [String] { return tail.joined(separator: "\n") }
        return terminal["tail"] as? String
    }

    /// Formats the newest conversation entries from `orca agent read <id> --json` for inline display.
    /// Keeps the last assistant/question entry (and the preceding user prompt when present).
    public static func parseChatTranscript(_ json: Data) -> String? {
        guard let value = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              value["ok"] as? Bool != false
        else { return nil }
        let result = value["result"] as? [String: Any] ?? value
        let rawEntries = (result["entries"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        let messages: [(label: String, text: String)] = rawEntries.compactMap { entry in
            let kind = entry["kind"] as? String ?? ""
            let text = (entry["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !text.isEmpty else { return nil }
            if kind == "question" { return ("Question", text) }
            if kind == "message" {
                let role = entry["role"] as? String ?? ""
                if role == "assistant" { return ("Assistant", text) }
                if role == "user" { return ("You", text) }
            }
            return nil
        }
        guard !messages.isEmpty else { return nil }
        let tail = messages.suffix(2)
        return tail.map { "\($0.label): \($0.text)" }.joined(separator: "\n\n")
    }

    /// The command or action a chat is waiting for permission to run, from
    /// `orca agent read <id> --json`, or nil when no approval is pending.
    public static func pendingApproval(_ json: Data) -> String? {
        guard let value = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              value["ok"] as? Bool != false
        else { return nil }
        let result = value["result"] as? [String: Any] ?? value
        let entries = (result["entries"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        guard var text = entries.last(where: { $0["kind"] as? String == "approval" && $0["pending"] as? Bool == true })?["text"] as? String
        else { return nil }
        // Orca wraps shell commands in one pair of backticks.
        if text.count > 1, text.hasPrefix("`"), text.hasSuffix("`") { text = String(text.dropFirst().dropLast()) }
        return text.isEmpty ? nil : text
    }

    public static func parseEnvironments(_ json: Data) -> [OrcaEnvironment] {
        records(json, key: "environments").compactMap { record in
            guard let id = record["id"] as? String, !id.isEmpty else { return nil }
            return OrcaEnvironment(id: id, name: record["name"] as? String ?? id)
        }
    }

    /// Prefix match in either direction on whole path components.
    public static func pathsMatch(_ a: String, _ b: String) -> Bool {
        let left = normalize(a)
        let right = normalize(b)
        guard !left.isEmpty, !right.isEmpty else { return false }
        if left == right { return true }
        return left.hasPrefix(right == "/" ? "/" : right + "/") || right.hasPrefix(left == "/" ? "/" : left + "/")
    }

    private static func normalize(_ path: String) -> String {
        var trimmed = path.trimmingCharacters(in: .whitespaces)
        while trimmed.count > 1 && trimmed.hasSuffix("/") { trimmed.removeLast() }
        return trimmed
    }

    private static func records(_ json: Data, key: String) -> [[String: Any]] {
        guard let value = try? JSONSerialization.jsonObject(with: json) else { return [] }
        let envelope = value as? [String: Any]
        guard envelope?["ok"] as? Bool != false else { return [] }
        let result = envelope?["result"] ?? value
        let records = (result as? [String: Any])?[key] ?? result
        return (records as? [Any] ?? []).compactMap { $0 as? [String: Any] }
    }
}

/// Decides whether an Orca agent owns a held hook request (see the headless rule:
/// requests nobody in Orca is waiting on are released so headless runs never hang).
public enum HeadlessRule {
    public static let window: TimeInterval = 6

    public struct Candidate {
        public let key: String
        public let provider: Provider
        public let needsPerson: Bool
        public let worktreePath: String?
        public let paneKey: String?
        public let needsSince: Date?

        public init(
            key: String, provider: Provider, needsPerson: Bool,
            worktreePath: String?, paneKey: String?, needsSince: Date?
        ) {
            self.key = key
            self.provider = provider
            self.needsPerson = needsPerson
            self.worktreePath = worktreePath
            self.paneKey = paneKey
            self.needsSince = needsSince
        }
    }

    /// Returns the key of the owning candidate, or nil if none owns the request yet.
    public static func owner(
        provider: Provider, cwd: String, paneKey: String?, arrival: Date, candidates: [Candidate]
    ) -> String? {
        let waiting = candidates.filter { $0.provider == provider && $0.needsPerson }
        guard !waiting.isEmpty else { return nil }
        let closest: ([Candidate]) -> Candidate? = { list in
            list.min { lhs, rhs in
                distance(lhs.needsSince, arrival) < distance(rhs.needsSince, arrival)
            }
        }

        if let paneKey, let match = waiting.first(where: { $0.paneKey == paneKey }) {
            return match.key
        }
        if !cwd.isEmpty {
            let byPath = waiting.filter { candidate in
                guard let path = candidate.worktreePath, !path.isEmpty else { return false }
                return OrcaDetails.pathsMatch(path, cwd)
            }
            if let match = closest(byPath) { return match.key }
        }
        // A request that names its cwd must match by path or paneKey.
        guard cwd.isEmpty else { return nil }
        // No cwd information: any agent of this provider that turned
        // blocked/waiting within the window around the request's arrival.
        let recent = waiting.filter { candidate in
            guard let since = candidate.needsSince else { return false }
            return abs(since.timeIntervalSince(arrival)) <= window
        }
        return closest(recent)?.key
    }

    private static func distance(_ date: Date?, _ arrival: Date) -> TimeInterval {
        date.map { abs($0.timeIntervalSince(arrival)) } ?? .greatestFiniteMagnitude
    }
}
