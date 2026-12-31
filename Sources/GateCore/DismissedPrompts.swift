import CryptoKit
import Foundation

/// Attention cards the person dismissed or opened, saved so a restart does not bring
/// them back. Keeps a hash of each prompt, not its text.
public struct DismissedPrompts: Equatable {
    public static let limit = 200

    private struct Entry: Codable, Equatable {
        let hash: String
        let at: Date
    }

    private var entries: [String: Entry]

    public init(data: Data? = nil) {
        entries = data.flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    public var data: Data { (try? JSONEncoder().encode(entries)) ?? Data() }

    public mutating func add(session: String, prompt: String, at date: Date = Date()) {
        entries[session] = Entry(hash: Self.hash(prompt), at: date)
        while entries.count > Self.limit, let oldest = entries.min(by: { $0.value.at < $1.value.at }) {
            entries[oldest.key] = nil
        }
    }

    /// Whether this prompt was dismissed. A different prompt forgets the old dismissal.
    public mutating func suppresses(session: String, prompt: String) -> Bool {
        guard let entry = entries[session] else { return false }
        if entry.hash == Self.hash(prompt) { return true }
        entries[session] = nil
        return false
    }

    public mutating func forget(session: String) {
        entries[session] = nil
    }

    private static func hash(_ prompt: String) -> String {
        SHA256.hash(data: Data(prompt.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
