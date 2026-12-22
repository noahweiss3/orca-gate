import Foundation
import GateCore

/// Finds the process behind a hook connection from its local TCP port.
enum HookOriginLookup {
    static func origin(clientPort: UInt16) async -> HookOrigin {
        async let owners = OrcaCLI.run(
            ["-nP", "-a", "-iTCP:\(clientPort)", "-sTCP:ESTABLISHED", "-Fp"], executable: "/usr/sbin/lsof"
        )
        async let listing = OrcaCLI.run(["-axwwo", "pid=,ppid=,command="], executable: "/bin/ps")
        guard case let .success(ownerData) = await owners, case let .success(listData) = await listing else {
            Log.error("could not identify the process behind hook port \(clientPort)")
            return .other
        }
        let own = ProcessInfo.processInfo.processIdentifier
        let pids = String(decoding: ownerData, as: UTF8.self).split(separator: "\n")
            .filter { $0.hasPrefix("p") }.compactMap { Int32($0.dropFirst()) }.filter { $0 != own }
        let processes = HookOrigin.parseProcesses(String(decoding: listData, as: UTF8.self))
        return pids.lazy.map { HookOrigin.of(pid: $0, in: processes) }.first { $0 != .other } ?? .other
    }
}
