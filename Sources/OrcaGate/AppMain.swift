import AppKit
import GateCore

@main
enum AppMain {
    static func main() {
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            let delegate = AppDelegate()
            app.delegate = delegate
            app.setActivationPolicy(.accessory)
            withExtendedLifetime(delegate) { app.run() }
        }
    }
}

/// Port and token, persisted in UserDefaults.
enum GateSettings {
    static let defaultPort: UInt16 = 47631
    private static let portKey = "hookPort"
    private static let tokenKey = "hookToken"

    static var port: UInt16 {
        get {
            let stored = UserDefaults.standard.integer(forKey: portKey)
            return (1024...65535).contains(stored) ? UInt16(stored) : defaultPort
        }
        set { UserDefaults.standard.set(Int(newValue), forKey: portKey) }
    }

    static var token: String {
        if let token = UserDefaults.standard.string(forKey: tokenKey), token.count == 32 {
            return token
        }
        let token = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        UserDefaults.standard.set(token, forKey: tokenKey)
        return token
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var controller: GateController!
    private var server: HookServer?
    private let token = GateSettings.token
    private var port = GateSettings.port
    private var demo: PanelDemo?

    private var claudeSettingsPath: String {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json").path
    }

    private var codexHooksPath: String {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/hooks.json").path
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let scene = PanelDemo.requestedScene() {
            // Debug only: draws sample states. No hook server, poller, hotkeys or hook install.
            demo = PanelDemo(scene: scene)
            return
        }
        Log.info("Orca Gate starting")
        let poller = OrcaPoller()
        controller = GateController(poller: poller)
        controller.panel = PanelView(
            onKey: { [weak self] key in self?.controller.handle(key) },
            onClose: { [weak self] in self?.controller.closeCurrent() }
        )
        controller.hotkeys = Hotkeys { [weak self] key in self?.controller.handle(key) }
        controller.onChange = { [weak self] in self?.updateStatusItem() }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateStatusItem()

        startServer()
        poller.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.releaseAll()
        controller?.hotkeys?.unregisterAll()
        controller?.poller.stop()
        server?.stop()
        Log.info("Orca Gate quit")
    }

    private func startServer() {
        let server = HookServer(port: port, token: token, callbacks: .init(
            permission: { [weak self] request, connection in
                self?.controller.hookArrived(request, connection: connection)
            }
        ))
        do {
            let bound = try server.start()
            self.server = server
            if bound != port {
                Log.info("port \(port) busy; using \(bound)")
                port = bound
                GateSettings.port = bound
                // Keep installed hooks pointing at the port we actually bound.
                if installers.contains(where: \.isInstalled) { installHooks(quiet: true) }
            } else {
                GateSettings.port = bound
            }
        } catch {
            Log.error("hook server failed to start: \(error)")
        }
    }

    // MARK: Status item

    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        let paused = controller.isPaused
        let count = controller.pendingCount
        let symbol = paused ? "shield.slash" : (count > 0 ? "shield.lefthalf.filled" : "shield")
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Orca Gate")
        image?.isTemplate = true
        button.image = image
        button.imagePosition = .imageLeading
        button.title = count > 0 ? " \(count)" : ""
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let items = controller.pendingItems
        if items.isEmpty {
            menu.addItem(disabled(controller.isPaused ? "Paused" : "Nothing pending"))
        } else {
            menu.addItem(disabled("Pending (\(items.count))"))
            for item in items {
                let title = GateController.title(of: item)
                let entry = NSMenuItem(
                    title: title.count > 80 ? String(title.prefix(79)) + "…" : title,
                    action: #selector(openPending(_:)), keyEquivalent: ""
                )
                entry.target = self
                entry.representedObject = GateController.id(of: item)
                entry.indentationLevel = 1
                menu.addItem(entry)
            }
        }
        menu.addItem(.separator())

        if controller.isPaused, let until = controller.pausedUntil {
            let formatter = DateFormatter()
            formatter.timeStyle = .short
            menu.addItem(item("Resume (paused until \(formatter.string(from: until)))", #selector(resume)))
        } else {
            menu.addItem(item("Pause for 15 min", #selector(pause)))
        }
        menu.addItem(.separator())

        if installers.contains(where: \.isInstalled) {
            menu.addItem(item("Uninstall hooks", #selector(uninstallHooks)))
        } else {
            menu.addItem(item("Install hooks", #selector(installHooksAction)))
        }
        menu.addItem(item("Remove Muster hooks", #selector(removeMuster)))
        menu.addItem(.separator())
        menu.addItem(disabled("Port \(port)"))
        menu.addItem(item("Quit Orca Gate", #selector(quit), key: "q"))
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    @objc private func openPending(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let item = controller.pendingItems.first(where: { GateController.id(of: $0) == id })
        else { return }
        controller.select(item)
        controller.open(item)
    }

    @objc private func pause() { controller.pause(minutes: 15) }
    @objc private func resume() { controller.resume() }
    @objc private func quit() { NSApp.terminate(nil) }

    // MARK: Hooks

    private var installers: [HookInstaller] {
        [
            HookInstaller(path: claudeSettingsPath, provider: .claude, port: port, token: token),
            HookInstaller(path: codexHooksPath, provider: .codex, port: port, token: token),
        ]
    }

    @objc private func installHooksAction() { installHooks(quiet: false) }

    private func installHooks(quiet: Bool) {
        var failures: [String] = []
        for installer in installers {
            do {
                try installer.install()
                Log.info("installed \(installer.provider.rawValue) hook in \(installer.path)")
            } catch {
                failures.append("\(installer.path): \(error)")
                Log.error("install \(installer.provider.rawValue) hook failed: \(error)")
            }
        }
        if !failures.isEmpty, !quiet { alert("Could not install hooks", failures.joined(separator: "\n")) }
    }

    @objc private func uninstallHooks() {
        var failures: [String] = []
        for installer in installers {
            do {
                try installer.uninstall()
                Log.info("uninstalled \(installer.provider.rawValue) hook from \(installer.path)")
            } catch {
                failures.append("\(installer.path): \(error)")
                Log.error("uninstall \(installer.provider.rawValue) hook failed: \(error)")
            }
        }
        if !failures.isEmpty { alert("Could not uninstall hooks", failures.joined(separator: "\n")) }
    }

    @objc private func removeMuster() {
        var failures: [String] = []
        for installer in installers {
            do {
                try installer.removeMuster()
                Log.info("removed Muster hooks from \(installer.path)")
            } catch {
                failures.append("\(installer.path): \(error)")
                Log.error("remove Muster hooks failed: \(error)")
            }
        }
        if !failures.isEmpty { alert("Could not remove Muster hooks", failures.joined(separator: "\n")) }
    }

    private func alert(_ title: String, _ message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }
}
