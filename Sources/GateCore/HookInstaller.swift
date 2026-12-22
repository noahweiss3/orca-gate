import Foundation

public struct HookInstaller {
    public let path: String
    public let provider: Provider
    public let port: UInt16
    public let token: String

    public init(path: String, provider: Provider, port: UInt16, token: String) {
        self.path = path
        self.provider = provider
        self.port = port
        self.token = token
    }

    public func install() throws {
        guard let group = gateGroup else { throw SettingsError.unsupportedProvider }
        try update(removing: isGateHandler, appending: group)
    }

    public func uninstall() throws {
        try update(removing: isGateHandler)
    }

    public func removeMuster() throws {
        try update { hasMarker($0, named: "X-Muster-Token") }
    }

    public var isInstalled: Bool {
        guard let settings = try? readSettings() else { return false }
        return settings.groups.contains { group in
            (group["hooks"] as? [Object])?.contains(where: isGateHandler) == true
        }
    }

    private typealias Object = [String: Any]

    private enum SettingsError: Error {
        case invalidSettings
        case unsupportedProvider
    }

    private var file: URL { URL(fileURLWithPath: path) }
    private var event: String { "PermissionRequest" }
    private var marker: String { "X-Orca-Gate-Token" }

    private var gateGroup: Object? {
        let url = "http://127.0.0.1:\(port)/\(provider.rawValue)/permission"
        switch provider {
        case .claude:
            return ["matcher": "*", "hooks": [[
                "type": "http", "url": url, "timeout": 3600, "headers": [marker: token],
            ]]]
        case .codex:
            let header = "\(marker): \(token)".replacingOccurrences(of: "'", with: "'\\''")
            let command = "/usr/bin/curl -s --max-time 600 -X POST -H 'Content-Type: application/json' -H '\(header)' --data-binary @- \(url) || true"
            return ["hooks": [["type": "command", "command": command, "timeout": 630]]]
        default:
            return nil
        }
    }

    private func hasMarker(_ handler: Object, named name: String) -> Bool {
        switch handler["type"] as? String {
        case "http":
            let headers = handler["headers"] as? Object ?? [:]
            return headers.keys.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
        case "command":
            guard let command = handler["command"] as? String else { return false }
            return command.range(of: name + ":", options: .caseInsensitive) != nil
        default:
            return false
        }
    }

    private func isGateHandler(_ handler: Object) -> Bool {
        switch provider {
        case .claude:
            return handler["type"] as? String == "http" && hasMarker(handler, named: marker)
        case .codex:
            return handler["type"] as? String == "command" && hasMarker(handler, named: marker)
        default:
            return false
        }
    }

    private func readSettings() throws -> (bytes: Data?, root: Object, events: Object, groups: [Object]) {
        let bytes: Data
        do {
            bytes = try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return (nil, [:], [:], [])
        }
        guard let root = try JSONSerialization.jsonObject(with: bytes) as? Object,
              let events = (root["hooks"] ?? Object()) as? Object,
              let groups = (events[event] ?? [Object]()) as? [Object]
        else { throw SettingsError.invalidSettings }
        return (bytes, root, events, groups)
    }

    private func update(removing shouldRemove: (Object) -> Bool, appending group: Object? = nil) throws {
        let settings = try readSettings()
        var groups = settings.groups.compactMap { group -> Object? in
            guard let handlers = group["hooks"] as? [Any] else { return group }
            let remaining = handlers.filter { handler in
                guard let handler = handler as? Object else { return true }
                return !shouldRemove(handler)
            }
            guard remaining.count != handlers.count else { return group }
            guard !remaining.isEmpty else { return nil }

            var updated = group
            updated["hooks"] = remaining
            return updated
        }
        if let group { groups.append(group) }
        guard !(groups as NSArray).isEqual(settings.groups as NSArray) else { return }

        var events = settings.events
        events[event] = groups.isEmpty ? nil : groups
        var root = settings.root
        root["hooks"] = events.isEmpty ? nil : events
        let updated = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])

        if let bytes = settings.bytes {
            let backup = URL(fileURLWithPath: path + ".orca-gate-backup")
            try writePrivately(bytes, to: backup)
        } else {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true
            )
        }
        try writePrivately(updated, to: file)
    }

    /// These files can hold hook tokens, so only the owner may read them.
    private func writePrivately(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
