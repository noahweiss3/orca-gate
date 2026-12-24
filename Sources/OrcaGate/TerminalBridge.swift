import AppKit
import Foundation
import GateCore

/// Approve/deny for terminal-sourced prompts, and "open thread" in Orca.
@MainActor
enum TerminalBridge {
    enum Outcome {
        case sent
        /// The screen no longer shows the same prompt; the item should be dropped.
        case stale
        case failed
    }

    /// Re-reads the screen and sends the approve or deny key only if the same
    /// permission prompt (same summary) is still showing.
    static func answer(_ request: PermissionRequest, allow: Bool) async -> Outcome {
        guard case let .terminal(handle, environment) = request.source else { return .failed }
        guard let screen = await OrcaPoller.readScreen(handle: handle, environment: environment) else {
            return .failed
        }
        guard case let .permission(summary, approve, deny) = ScreenClassifier.classify(screen),
              summary == request.summary
        else {
            Log.info("terminal \(handle): prompt changed before answering; dropping item")
            return .stale
        }
        let key = allow ? approve : deny
        let arguments = OrcaCLI.withEnvironment(
            ["terminal", "send", "--terminal", handle, "--text", text(for: key)], environment
        )
        switch await OrcaCLI.run(arguments) {
        case .success:
            Log.info("terminal \(handle): sent \(allow ? "approve" : "deny") for \(request.summary)")
            return .sent
        case let .failure(error):
            Log.error("terminal send \(handle): \(error)")
            return .failed
        }
    }

    static func text(for key: KeyInput) -> String {
        switch key {
        case .enter: return "\r"
        case let .text(value): return value
        case .escape: return "\u{1b}"
        }
    }

    /// Shows the terminal tab in Orca (when a handle is known) and activates Orca.
    static func openThread(handle: String?, environment: String?) async {
        if let handle {
            let arguments = OrcaCLI.withEnvironment(["terminal", "switch", "--terminal", handle], environment)
            if case let .failure(error) = await OrcaCLI.run(arguments) {
                Log.error("terminal switch \(handle): \(error)")
            }
        }
        activateOrca()
    }

    /// Shows the worktree in Orca (best effort for chat threads, which have no terminal
    /// handle or CLI command to focus a specific chat tab) and activates Orca.
    static func openWorktree(selector: String?, environment: String?) async {
        if let selector {
            let arguments = OrcaCLI.withEnvironment(["worktree", "activate", "--worktree", selector], environment)
            if case let .failure(error) = await OrcaCLI.run(arguments) {
                Log.error("worktree activate \(selector): \(error)")
            }
        }
        activateOrca()
    }

    static func activateOrca() {
        let appURL = URL(fileURLWithPath: OrcaCLI.appPath)
        if let bundleID = orcaBundleID,
           let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            running.activate()
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { _, error in
            if let error { Log.error("activate Orca: \(error)") }
        }
    }

    /// Read at runtime from Orca's Info.plist rather than hard-coded.
    static let orcaBundleID: String? = {
        let plist = URL(fileURLWithPath: OrcaCLI.appPath).appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return info["CFBundleIdentifier"] as? String
    }()
}
