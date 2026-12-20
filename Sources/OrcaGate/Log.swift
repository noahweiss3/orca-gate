import Foundation
import os

/// os.Logger plus a plain-text log at ~/Library/Logs/OrcaGate.log.
/// The file is truncated to its last 512 KB once it grows past 1 MB.
enum Log {
    static let subsystem = "dev.noahweiss.orcagate"
    private static let logger = Logger(subsystem: subsystem, category: "app")
    private static let queue = DispatchQueue(label: "dev.noahweiss.orcagate.log")
    private static let maxBytes: UInt64 = 1024 * 1024
    private static let keepBytes = 512 * 1024

    static let fileURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/OrcaGate.log")

    static func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
        write("INFO", message)
    }

    static func error(_ message: String) {
        logger.error("\(message, privacy: .public)")
        write("ERROR", message)
    }

    static func debug(_ message: String) {
        logger.debug("\(message, privacy: .public)")
    }

    private static func write(_ level: String, _ message: String) {
        let line = "\(ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withInternetDateTime])) [\(level)] \(message)\n"
        let url = fileURL
        queue.async {
            let manager = FileManager.default
            if !manager.fileExists(atPath: url.path) {
                try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                manager.createFile(atPath: url.path, contents: nil)
            }
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            defer { try? handle.close() }
            let size = (try? handle.seekToEnd()) ?? 0
            if size > maxBytes {
                try? handle.close()
                truncate(url)
                guard let reopened = try? FileHandle(forWritingTo: url) else { return }
                _ = try? reopened.seekToEnd()
                try? reopened.write(contentsOf: Data(line.utf8))
                try? reopened.close()
                return
            }
            try? handle.write(contentsOf: Data(line.utf8))
        }
    }

    private static func truncate(_ url: URL) {
        guard let data = try? Data(contentsOf: url) else { return }
        var tail = data.suffix(keepBytes)
        if let newline = tail.firstIndex(of: UInt8(ascii: "\n")) {
            tail = tail[tail.index(after: newline)...]
        }
        try? Data(tail).write(to: url, options: .atomic)
    }
}
