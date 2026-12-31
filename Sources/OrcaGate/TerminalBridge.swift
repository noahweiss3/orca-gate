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
    /// When `newWindow` is true, asks the local desktop app to open the worktree in a
    /// new window (which also works for paired remote hosts).
    static func openWorktree(
        selector: String?, environment: String?, hostName: String?, newWindow: Bool
    ) async {
        if let selector {
            if newWindow {
                var arguments = ["open", "--new-window", "--worktree", selector]
                if environment != nil, let hostName, !hostName.isEmpty, hostName != "local" {
                    arguments += ["--host", hostName]
                }
                if case let .failure(error) = await OrcaCLI.run(arguments) {
                    Log.error("open --new-window \(selector): \(error)")
                } else {
                    Log.info("opened worktree in new window: \(selector)\(hostName.map { " (\($0))" } ?? "")")
                }
            } else if environment == nil {
                let arguments = ["worktree", "activate", "--worktree", selector]
                if case let .failure(error) = await OrcaCLI.run(arguments) {
                    Log.error("worktree activate \(selector): \(error)")
                } else {
                    Log.info("requested worktree activate: \(selector)")
                }
            } else {
                Log.info("skipping worktree activate for remote host \(hostName ?? environment ?? "remote") (no remote desktop window)")
            }
        }
        activateOrca()
    }

    /// Reads the newest conversation entries for an Orca chat session.
    static func readChat(sessionID: String, environment: String?) async -> String? {
        let arguments = OrcaCLI.withEnvironment(
            ["agent", "read", "orca_session_id:\(sessionID)", "--limit", "12", "--json"], environment
        )
        switch await OrcaCLI.run(arguments) {
        case let .success(data):
            return OrcaDetails.parseChatTranscript(data)
        case let .failure(error):
            Log.error("agent read \(sessionID): \(error)")
            return nil
        }
    }

    /// The approval an Orca chat is waiting on. The outer nil means the read failed.
    static func readApproval(sessionID: String, environment: String?) async -> String?? {
        let arguments = OrcaCLI.withEnvironment(
            ["agent", "read", "orca_session_id:\(sessionID)", "--limit", "20", "--json"], environment
        )
        switch await OrcaCLI.run(arguments) {
        case let .success(data):
            return .some(OrcaDetails.pendingApproval(data))
        case let .failure(error):
            Log.error("agent read \(sessionID): \(error)")
            return nil
        }
    }

    /// Sends a reply message to an Orca chat session.
    static func sendChat(sessionID: String, environment: String?, text: String) async -> Bool {
        let arguments = OrcaCLI.withEnvironment(
            ["agent", "send", "orca_session_id:\(sessionID)", "--text", text, "--json"], environment
        )
        switch await OrcaCLI.run(arguments) {
        case .success:
            Log.info("sent inline reply to chat \(sessionID)")
            return true
        case let .failure(error):
            Log.error("agent send \(sessionID): \(error)")
            return false
        }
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
