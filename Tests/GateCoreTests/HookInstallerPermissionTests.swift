import Foundation
import GateCore
import Testing

/// Settings files and their backups can hold hook tokens, so only the owner may read them.
@Test func installKeepsSettingsAndBackupPrivateToTheOwner() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    func mode(_ path: String) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
    }

    let existing = folder.appendingPathComponent("settings.json").path
    try Data("{}".utf8).write(to: URL(fileURLWithPath: existing))
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: existing)
    try HookInstaller(path: existing, provider: .claude, port: 1234, token: "t").install()
    #expect(try mode(existing) == 0o600)
    #expect(try mode(existing + ".orca-gate-backup") == 0o600)

    let fresh = folder.appendingPathComponent("hooks.json").path
    try HookInstaller(path: fresh, provider: .codex, port: 1234, token: "t").install()
    #expect(try mode(fresh) == 0o600)
}
