import Foundation

/// Runs the Orca CLI off the main thread with a hard timeout.
enum OrcaCLI {
    static let path = "/Applications/Orca.app/Contents/Resources/bin/orca"
    static let appPath = "/Applications/Orca.app"

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    static func run(
        _ arguments: [String], executable: String = path, timeout: TimeInterval = 5
    ) async -> Result<Data, Failure> {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: runBlocking(arguments, executable: executable, timeout: timeout))
            }
        }
    }

    /// Appends `--environment <id>` when targeting a saved remote runtime.
    static func withEnvironment(_ arguments: [String], _ environment: String?) -> [String] {
        guard let environment, !environment.isEmpty else { return arguments }
        return arguments + ["--environment", environment]
    }

    private final class Buffer: @unchecked Sendable {
        var data = Data()
    }

    private static func runBlocking(
        _ arguments: [String], executable: String, timeout: TimeInterval
    ) -> Result<Data, Failure> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }

        let stdout = Buffer()
        let stderr = Buffer()
        let readers = DispatchGroup()
        do {
            try process.run()
        } catch {
            return .failure(Failure(description: "orca \(arguments.first ?? ""): launch failed: \(error)"))
        }
        // Drain both pipes concurrently so a large output never blocks the child.
        readers.enter()
        DispatchQueue.global(qos: .utility).async {
            stdout.data = out.fileHandleForReading.readDataToEndOfFile()
            readers.leave()
        }
        readers.enter()
        DispatchQueue.global(qos: .utility).async {
            stderr.data = err.fileHandleForReading.readDataToEndOfFile()
            readers.leave()
        }

        let command = arguments.prefix(2).joined(separator: " ")
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if finished.wait(timeout: .now() + 1) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = finished.wait(timeout: .now() + 1)
            }
            _ = readers.wait(timeout: .now() + 1)
            return .failure(Failure(description: "orca \(command): timed out after \(Int(timeout)) s"))
        }
        _ = readers.wait(timeout: .now() + 2)

        guard process.terminationStatus == 0 else {
            let message = String(decoding: stderr.data.prefix(400), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(Failure(description: "orca \(command): exit \(process.terminationStatus) \(message)"))
        }
        return .success(stdout.data)
    }
}
