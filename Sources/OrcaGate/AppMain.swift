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

/// Port, token and panel settings, persisted in UserDefaults.
enum GateSettings {
    static let defaultPort: UInt16 = 47631
    private static let portKey = "hookPort"
    private static let tokenKey = "hookToken"
    private static let arrivalKey = "dockArrival"
    private static let dockStyleKey = "dockTabStyle"
    private static let openChatNewWindowKey = "openChatInNewWindow"
    private static let dismissedKey = "dismissedPrompts"

    /// Settings > Open chat threads in a new window. Default: on.
    static var openChatInNewWindow: Bool {
        get {
            if UserDefaults.standard.object(forKey: openChatNewWindowKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: openChatNewWindowKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: openChatNewWindowKey) }
    }

    static var dismissedPrompts: DismissedPrompts {
        get { DismissedPrompts(data: UserDefaults.standard.data(forKey: dismissedKey)) }
        set { UserDefaults.standard.set(newValue.data, forKey: dismissedKey) }
    }

    /// Settings > When a new request arrives. Default: stay docked.
    static var arrivalBehavior: DockState.Arrival {
        get { UserDefaults.standard.string(forKey: arrivalKey).flatMap(DockState.Arrival.init(rawValue:)) ?? .stayDocked }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: arrivalKey) }
    }

    /// Settings > Dock tab style. Default: C, the glass tile.
    static var dockStyle: DockStyle {
        get { UserDefaults.standard.string(forKey: dockStyleKey).flatMap(DockStyle.init(rawValue:)) ?? .tile }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: dockStyleKey) }
    }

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
        controller.arrivalBehavior = GateSettings.arrivalBehavior
        controller.dockStyle = GateSettings.dockStyle
        controller.openChatInNewWindow = GateSettings.openChatInNewWindow
        controller.panel = PanelView(
            onCommand: { [weak self] command in self?.controller.handle(command) },
            onClose: { [weak self] in self?.controller.closeCurrent() },
            onSendReply: { [weak self] text in self?.controller.sendReply(text) }
        )
        controller.hotkeys = Hotkeys { [weak self] command in self?.controller.handle(command) }
        controller.onChange = { [weak self] in self?.updateStatusItem() }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        // Clear all and Dock panel are disabled by hand when nothing is pending.
        menu.autoenablesItems = false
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

        let clear = item("Clear all", #selector(clearAll), key: "\u{8}", modifiers: [.option, .shift])
        clear.toolTip = "Hide every card without approving anything. Hook requests go back to the agent's own prompt."
        clear.isEnabled = !items.isEmpty
        menu.addItem(clear)
        if controller.isDocked {
            menu.addItem(item("Show panel", #selector(showPanel), key: Self.arrowKey(NSLeftArrowFunctionKey), modifiers: .option))
        } else {
            let dock = item("Dock panel", #selector(dockPanel), key: Self.arrowKey(NSRightArrowFunctionKey), modifiers: .option)
            dock.isEnabled = !items.isEmpty
            menu.addItem(dock)
        }
        menu.addItem(.separator())

        if controller.isPaused, let until = controller.pausedUntil {
            let formatter = DateFormatter()
            formatter.timeStyle = .short
            menu.addItem(item("Resume (paused until \(formatter.string(from: until)))", #selector(resume)))
        } else {
            menu.addItem(item("Pause for 15 min", #selector(pause)))
        }
        menu.addItem(settingsItem())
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

    private func item(
        _ title: String, _ action: Selector, key: String = "", modifiers: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = self
        return item
    }

    private static func arrowKey(_ key: Int) -> String {
        UnicodeScalar(key).map { String(Character($0)) } ?? ""
    }

    /// Settings submenu: arrival behavior and dock tab style, checkmarked and live.
    private func settingsItem() -> NSMenuItem {
        let submenu = NSMenu(title: "Settings")
        submenu.autoenablesItems = false
        submenu.addItem(.sectionHeader(title: "When a new request arrives"))
        let behaviors: [(DockState.Arrival, String)] = [(.expand, "Expand the panel"), (.stayDocked, "Stay docked")]
        for (behavior, title) in behaviors {
            let entry = item(title, #selector(setArrival(_:)))
            entry.representedObject = behavior.rawValue
            entry.state = controller.arrivalBehavior == behavior ? .on : .off
            submenu.addItem(entry)
        }
        submenu.addItem(.separator())
        submenu.addItem(.sectionHeader(title: "Dock tab style"))
        for style in DockStyle.allCases {
            let entry = item(style.title, #selector(setDockStyle(_:)))
            entry.representedObject = style.rawValue
            entry.state = controller.dockStyle == style ? .on : .off
            submenu.addItem(entry)
        }
        submenu.addItem(.separator())
        let newWindowItem = item("Open chat threads in a new window", #selector(toggleOpenChatNewWindow))
        newWindowItem.state = controller.openChatInNewWindow ? .on : .off
        submenu.addItem(newWindowItem)
        let settings = NSMenuItem(title: "Settings", action: nil, keyEquivalent: "")
        settings.submenu = submenu
        return settings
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

    @objc private func clearAll() { controller.clearAll(from: "menu") }
    @objc private func dockPanel() { controller.dockPanel() }
    @objc private func showPanel() { controller.undockPanel() }

    @objc private func setArrival(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let behavior = DockState.Arrival(rawValue: raw) else { return }
        GateSettings.arrivalBehavior = behavior
        controller.arrivalBehavior = behavior
        Log.info("setting: when a new request arrives -> \(behavior.rawValue)")
    }

    @objc private func setDockStyle(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let style = DockStyle(rawValue: raw) else { return }
        GateSettings.dockStyle = style
        controller.dockStyle = style
        Log.info("setting: dock tab style -> \(style.title)")
    }

    @objc private func toggleOpenChatNewWindow() {
        let next = !controller.openChatInNewWindow
        GateSettings.openChatInNewWindow = next
        controller.openChatInNewWindow = next
        Log.info("setting: open chat threads in a new window -> \(next)")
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
