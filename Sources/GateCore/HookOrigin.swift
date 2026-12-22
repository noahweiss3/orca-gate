import Foundation

/// Which process sent a permission hook. The process tree picks out the exact chat when
/// several share a folder, and tells a chat's agent apart from headless runs it starts.
public enum HookOrigin: Equatable {
    /// `scratchID` is the chat's scratch folder name, when the agent was given one.
    case orcaChat(scratchID: String?)
    case other

    public struct ProcessRow: Sendable {
        public let parent: Int32
        public let command: String
    }

    /// Parses `ps -axwwo pid=,ppid=,command=`.
    public static func parseProcesses(_ output: String) -> [Int32: ProcessRow] {
        var rows: [Int32: ProcessRow] = [:]
        for line in output.split(separator: "\n") {
            let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard fields.count == 3, let pid = Int32(fields[0]), let parent = Int32(fields[1]) else { continue }
            rows[pid] = ProcessRow(parent: parent, command: String(fields[2]))
        }
        return rows
    }

    /// Walks up to the nearest agent process. It is a chat only if Orca's launcher is
    /// its direct parent; an agent started by a shell or another agent is not.
    public static func of(pid: Int32, in processes: [Int32: ProcessRow]) -> HookOrigin {
        var current = pid
        var seen: Set<Int32> = []
        while let row = processes[current], seen.insert(current).inserted {
            if ["claude", "codex"].contains(executable(row.command)) {
                guard let parent = processes[row.parent], executable(parent.command) == "orca-provider-exec"
                else { return .other }
                return .orcaChat(scratchID: scratchID(in: row.command))
            }
            current = row.parent
        }
        return .other
    }

    /// A pane key ends in the scratch ID written as a UUID. Making it a valid UUID
    /// rewrites the version and variant digits, so those two are not compared.
    public static func scratchID(_ id: String, matchesPaneKey paneKey: String) -> Bool {
        let left = Array(id.lowercased())
        let right = Array(paneKey.suffix(36).lowercased().filter { $0 != "-" })
        guard left.count == 32, right.count == 32 else { return false }
        return left.indices.allSatisfy { $0 == 12 || $0 == 16 || left[$0] == right[$0] }
    }

    private static func executable(_ command: String) -> String {
        let path = command.prefix { $0 != " " }
        return String(path.split(separator: "/").last ?? "")
    }

    private static func scratchID(in command: String) -> String? {
        guard let range = command.range(of: "/chat-scratch/") else { return nil }
        let id = command[range.upperBound...].prefix(while: \.isHexDigit)
        return id.count == 32 ? String(id) : nil
    }
}
