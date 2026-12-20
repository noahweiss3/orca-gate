import Foundation
import GateCore
import Testing

private let port: UInt16 = 51425
private let token = "test-gate-token"

private func withSettings(
    _ initial: Data,
    provider: Provider = .claude,
    run: (URL, HookInstaller) throws -> Void
) throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent(provider == .claude ? "settings.json" : "hooks.json")
    try initial.write(to: file)
    try run(file, HookInstaller(path: file.path, provider: provider, port: port, token: token))
}

private func fixtureSettings() throws -> Data {
    try Data(contentsOf: fixtureURL("settings", extension: "json"))
}

private func backup(_ file: URL) -> URL {
    URL(fileURLWithPath: file.path + ".orca-gate-backup")
}

private func claudeGroup(port: UInt16, token: String) -> NSDictionary {
    ["matcher": "*", "hooks": [[
        "type": "http",
        "url": "http://127.0.0.1:\(port)/claude/permission",
        "timeout": 3600,
        "headers": ["X-Orca-Gate-Token": token],
    ]]] as NSDictionary
}

private func codexGroup() -> NSDictionary {
    ["hooks": [[
        "type": "command",
        "command": "/usr/bin/curl -s --max-time 600 -X POST -H 'Content-Type: application/json' -H 'X-Orca-Gate-Token: test-gate-token' --data-binary @- http://127.0.0.1:51425/codex/permission || true",
        "timeout": 630,
    ]]] as NSDictionary
}

private func appendingPermissionGroup(_ group: NSDictionary, to data: Data) throws -> NSDictionary {
    let original = try jsonObject(data)
    let expected = try #require(original.mutableCopy() as? NSMutableDictionary)
    var events = try #require(expected["hooks"] as? [String: [NSDictionary]])
    events["PermissionRequest", default: []].append(group)
    expected["hooks"] = events
    return expected
}

@Test func claudeInstallAppendsExactGroupAndPreservesForeignSettings() throws {
    let original = try fixtureSettings()
    try withSettings(original) { path, installer in
        #expect(!installer.isInstalled)
        try installer.install()
        #expect(installer.isInstalled)
        let expected = try appendingPermissionGroup(claudeGroup(port: port, token: token), to: original)
        #expect(try jsonObject(Data(contentsOf: path)) == expected)
    }
}

@Test func claudeInstallCreatesOnlyPermissionRequestInEmptySettings() throws {
    try withSettings(Data("{}".utf8)) { path, installer in
        try installer.install()
        let expected = ["hooks": ["PermissionRequest": [claudeGroup(port: port, token: token)]]]
        #expect(try jsonObject(Data(contentsOf: path)) == expected as NSDictionary)
    }
}

@Test func codexInstallUsesExactCurlCommandAndPreservesForeignEvents() throws {
    let original = Data("""
        {"profile":"keep","hooks":{"Stop":[{"hooks":[{"type":"command","command":"orca-hook stop"}]}]}}
        """.utf8)
    try withSettings(original, provider: .codex) { path, installer in
        try installer.install()
        #expect(installer.isInstalled)
        let expected = try appendingPermissionGroup(codexGroup(), to: original)
        #expect(try jsonObject(Data(contentsOf: path)) == expected)
    }
}

@Test func reinstallIsByteIdenticalForClaudeAndCodex() throws {
    for provider: Provider in [.claude, .codex] {
        let original = try fixtureSettings()
        try withSettings(original, provider: provider) { path, installer in
            try installer.install()
            let installed = try Data(contentsOf: path)
            #expect(installed != original)
            #expect(installer.isInstalled)
            try installer.install()
            #expect(try Data(contentsOf: path) == installed)
            #expect(try Data(contentsOf: backup(path)) == original)
        }
    }
}

@Test func reinstallReplacesOldPortAndTokenWithoutDuplicatingGroup() throws {
    let original = try fixtureSettings()
    try withSettings(original) { path, installer in
        let earlier = HookInstaller(path: path.path, provider: .claude, port: 49152, token: "old-token")
        try earlier.install()
        let earlierBytes = try Data(contentsOf: path)
        let earlierExpected = try appendingPermissionGroup(
            claudeGroup(port: 49152, token: "old-token"), to: original
        )
        #expect(try jsonObject(earlierBytes) == earlierExpected)
        try installer.install()
        let expected = try appendingPermissionGroup(claudeGroup(port: port, token: token), to: original)
        #expect(try jsonObject(Data(contentsOf: path)) == expected)
        #expect(try Data(contentsOf: backup(path)) == earlierBytes)
    }
}

@Test func uninstallRemovesClaudeGroupAndPreservesOtherSettings() throws {
    let original = try fixtureSettings()
    let installed = try appendingPermissionGroup(claudeGroup(port: port, token: token), to: original)
    let installedBytes = try JSONSerialization.data(withJSONObject: installed)
    try withSettings(installedBytes) { path, installer in
        #expect(installer.isInstalled)
        try installer.uninstall()
        #expect(!installer.isInstalled)
        #expect(try jsonObject(Data(contentsOf: path)) == jsonObject(original))
        #expect(try Data(contentsOf: backup(path)) == installedBytes)
    }
}

@Test func uninstallRemovesOnlyGateHandlersWithinMixedGroups() throws {
    let installed = Data("""
        {"hooks":{"PermissionRequest":[
          {"matcher":"*","hooks":[
            {"type":"http","headers":{"X-Orca-Gate-Token":"old-token"},"url":"http://127.0.0.1:49152/claude/permission"},
            {"type":"http","headers":{"X-Muster-Token":"muster"},"url":"http://127.0.0.1:6000"}
          ]},
          {"matcher":"Edit","hooks":[
            {"type":"http","headers":{"X-Orca-Gate-Token":"other-token"},"url":"http://127.0.0.1:49153/claude/permission"}
          ]}
        ]}}
        """.utf8)
    let expected = Data("""
        {"hooks":{"PermissionRequest":[{"matcher":"*","hooks":[
          {"type":"http","headers":{"X-Muster-Token":"muster"},"url":"http://127.0.0.1:6000"}
        ]}]}}
        """.utf8)
    try withSettings(installed) { path, installer in
        try installer.uninstall()
        #expect(try jsonObject(Data(contentsOf: path)) == jsonObject(expected))
    }
}

@Test func codexUninstallPrunesEmptyPermissionEventAndPreservesStop() throws {
    let original = Data("""
        {"hooks":{"Stop":[{"hooks":[{"type":"command","command":"orca-hook stop"}]}]}}
        """.utf8)
    let installed = try appendingPermissionGroup(codexGroup(), to: original)
    let installedBytes = try JSONSerialization.data(withJSONObject: installed)
    try withSettings(installedBytes, provider: .codex) { path, installer in
        #expect(installer.isInstalled)
        try installer.uninstall()
        #expect(!installer.isInstalled)
        #expect(try jsonObject(Data(contentsOf: path)) == jsonObject(original))
        #expect(try Data(contentsOf: backup(path)) == installedBytes)
    }
}

@Test func removeMusterPreservesOrcaAndGateInClaudeSettings() throws {
    let fixture = try fixtureSettings()
    let installed = try appendingPermissionGroup(claudeGroup(port: port, token: token), to: fixture)
    let installedBytes = try JSONSerialization.data(withJSONObject: installed)
    let expected = try #require(installed.mutableCopy() as? NSMutableDictionary)
    var events = try #require(expected["hooks"] as? [String: [[String: Any]]])
    var groups = try #require(events["PermissionRequest"])
    groups[0]["hooks"] = [["type": "command", "command": "/Users/example/.orca/bin/orca-hook permission"]]
    events["PermissionRequest"] = groups
    expected["hooks"] = events
    try withSettings(installedBytes) { path, installer in
        try installer.removeMuster()
        #expect(try jsonObject(Data(contentsOf: path)) == expected)
        #expect(try Data(contentsOf: backup(path)) == installedBytes)
    }
}

@Test func removeMusterPrunesItsCodexCommandButKeepsGate() throws {
    let initial = Data("""
        {"hooks":{"PermissionRequest":[
          {"hooks":[{"type":"command","command":"curl -H 'X-Muster-Token: old' http://localhost:5000"}]}
        ]}}
        """.utf8)
    let installed = try appendingPermissionGroup(codexGroup(), to: initial)
    let installedBytes = try JSONSerialization.data(withJSONObject: installed)
    try withSettings(installedBytes, provider: .codex) { path, installer in
        try installer.removeMuster()
        let expected = ["hooks": ["PermissionRequest": [codexGroup()]]]
        #expect(try jsonObject(Data(contentsOf: path)) == expected as NSDictionary)
        #expect(try Data(contentsOf: backup(path)) == installedBytes)
    }
}

@Test func installBacksUpOriginalBytesBeforeWriting() throws {
    let original = try fixtureSettings()
    try withSettings(original) { path, installer in
        try installer.install()
        #expect(try Data(contentsOf: path) != original)
        #expect(try Data(contentsOf: backup(path)) == original)
    }
}
