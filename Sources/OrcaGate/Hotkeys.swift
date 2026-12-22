import Carbon
import Foundation
import GateCore

/// Everything a global hotkey or a panel control can ask for. `.key` goes through
/// GateCore's KeyRouter; the rest are app-level stack actions.
enum GateCommand: Hashable {
    case key(Key)
    /// Option-Shift-Delete: release or dismiss every card without approving anything.
    case clearAll
    /// Option-Right: collapse the stack to the tab at the screen edge.
    case dock
    /// Option-Left: bring the stack back from the tab.
    case undock
}

/// Global hotkeys via Carbon RegisterEventHotKey. Only the commands passed to
/// `register(_:)` are grabbed; everything else is released back to the system.
@MainActor
final class Hotkeys {
    private var registered: [GateCommand: EventHotKeyRef] = [:]
    private var handlerRef: EventHandlerRef?
    private let onPress: (GateCommand) -> Void
    nonisolated private static let signature: OSType = 0x4F_47_54_45 // "OGTE"

    private static let commands: [GateCommand] = Key.allCases.map(GateCommand.key) + [.clearAll, .dock, .undock]

    init(onPress: @escaping (GateCommand) -> Void) {
        self.onPress = onPress
        installHandler()
    }

    /// Registers exactly `commands` and unregisters every other one.
    func register(_ commands: Set<GateCommand>) {
        for (command, ref) in registered where !commands.contains(command) {
            UnregisterEventHotKey(ref)
            registered[command] = nil
        }
        for command in commands where registered[command] == nil {
            let (code, modifiers) = Self.binding(for: command)
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: Self.identifier(for: command))
            let status = RegisterEventHotKey(code, modifiers, id, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                registered[command] = ref
            } else {
                Log.error("hotkey \(command) registration failed: \(status)")
            }
        }
    }

    func unregisterAll() { register([]) }

    private func installHandler() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID
            )
            guard status == noErr, hotKeyID.signature == Hotkeys.signature else {
                return OSStatus(eventNotHandledErr)
            }
            let identifier = hotKeyID.id
            // Carbon delivers application-target events on the main thread.
            MainActor.assumeIsolated {
                let hotkeys = Unmanaged<Hotkeys>.fromOpaque(context).takeUnretainedValue()
                hotkeys.pressed(identifier)
            }
            return noErr
        }, 1, &spec, context, &handlerRef)
        if status != noErr { Log.error("hotkey handler install failed: \(status)") }
    }

    private func pressed(_ identifier: UInt32) {
        // A key unregistered a moment ago can still deliver one queued press; drop it.
        guard let command = Self.commands.first(where: { Self.identifier(for: $0) == identifier }),
              registered[command] != nil
        else { return }
        onPress(command)
    }

    private static func identifier(for command: GateCommand) -> UInt32 {
        UInt32(commands.firstIndex(of: command)! + 1)
    }

    private static func binding(for command: GateCommand) -> (UInt32, UInt32) {
        let option = UInt32(optionKey)
        switch command {
        case .key(.optReturn): return (UInt32(kVK_Return), option)
        case .key(.optDelete): return (UInt32(kVK_Delete), option)
        case .key(.optTab): return (UInt32(kVK_Tab), option)
        case .key(.optDown): return (UInt32(kVK_DownArrow), option)
        case .key(.optUp): return (UInt32(kVK_UpArrow), option)
        case .key(.optO): return (UInt32(kVK_ANSI_O), option)
        case .key(.escape): return (UInt32(kVK_Escape), 0)
        case .clearAll: return (UInt32(kVK_Delete), option | UInt32(shiftKey))
        case .dock: return (UInt32(kVK_RightArrow), option)
        case .undock: return (UInt32(kVK_LeftArrow), option)
        }
    }
}
