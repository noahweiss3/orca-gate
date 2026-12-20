import Foundation

public struct OrcaAgent {
    public let id: UUID
    public let orcaSessionId: String
    public let kind: String
    public let provider: Provider
    public let state: String
    public let hostId: String?
    public let paneKey: String?
    public let title: String
    public let workspace: String?
    public let updatedAt: String?

    public init(
        id: UUID = UUID(),
        orcaSessionId: String,
        kind: String,
        provider: Provider,
        state: String,
        hostId: String? = nil,
        paneKey: String? = nil,
        title: String,
        workspace: String? = nil,
        updatedAt: String? = nil
    ) {
        self.id = id
        self.orcaSessionId = orcaSessionId
        self.kind = kind
        self.provider = provider
        self.state = state
        self.hostId = hostId
        self.paneKey = paneKey
        self.title = title
        self.workspace = workspace
        self.updatedAt = updatedAt
    }

    public var needsPerson: Bool { state == "blocked" || state == "waiting" }
}

public struct OrcaTerminal {
    public let handle: String
    public let title: String
    public let agentIdentity: String?
    public let preview: String?
    public let executionHostId: String?
    public let worktreePath: String?
    public let writable: Bool

    public init(
        handle: String,
        title: String,
        agentIdentity: String?,
        preview: String?,
        executionHostId: String?,
        worktreePath: String?,
        writable: Bool
    ) {
        self.handle = handle
        self.title = title
        self.agentIdentity = agentIdentity
        self.preview = preview
        self.executionHostId = executionHostId
        self.worktreePath = worktreePath
        self.writable = writable
    }
}

public enum OrcaAgents {
    public static func parseAgents(_ json: Data) -> [OrcaAgent] {
        records(json, key: "agents").compactMap { record in
            guard let session = record["orcaSessionId"] as? String,
                  let kind = record["kind"] as? String,
                  let state = record["state"] as? String,
                  let title = record["title"] as? String
            else { return nil }

            return OrcaAgent(
                orcaSessionId: session, kind: kind,
                provider: Provider(rawValue: record["agent"] as? String ?? "") ?? .other,
                state: state, hostId: record["hostId"] as? String,
                paneKey: record["paneKey"] as? String, title: title,
                workspace: record["workspace"] as? String, updatedAt: record["updatedAt"] as? String
            )
        }
    }

    public static func parseTerminals(_ json: Data) -> [OrcaTerminal] {
        records(json, key: "terminals").compactMap { record in
            guard let handle = record["handle"] as? String,
                  let title = record["title"] as? String
            else { return nil }

            return OrcaTerminal(
                handle: handle, title: title,
                agentIdentity: record["agentIdentity"] as? String, preview: record["preview"] as? String,
                executionHostId: record["executionHostId"] as? String,
                worktreePath: record["worktreePath"] as? String,
                writable: record["writable"] as? Bool ?? false
            )
        }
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
