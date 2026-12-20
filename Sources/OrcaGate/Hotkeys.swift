import Carbon
import Foundation
import GateCore

/// Global hotkeys via Carbon RegisterEventHotKey. Only the keys passed to
/// `register(_:)` are grabbed; everything else is released back to the system.
@MainActor
final class Hotkeys {
    private var registered: [Key: EventHotKeyRef] = [:]
    private var handlerRef: EventHandlerRef?
    private let onPress: (Key) -> Void
    nonisolated private static let signature: OSType = 0x4F_47_54_45 // "OGTE"

    init(onPress: @escaping (Key) -> Void) {
        self.onPress = onPress
        installHandler()
    }

    /// Registers exactly `keys` and unregisters every other key.
    func register(_ keys: Set<Key>) {
        for (key, ref) in registered where !keys.contains(key) {
            UnregisterEventHotKey(ref)
            registered[key] = nil
        }
        for key in keys where registered[key] == nil {
            let (code, modifiers) = Self.binding(for: key)
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: Self.identifier(for: key))
            let status = RegisterEventHotKey(code, modifiers, id, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                registered[key] = ref
            } else {
                Log.error("hotkey \(key) registration failed: \(status)")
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
        guard let key = Key.allCases.first(where: { Self.identifier(for: $0) == identifier }) else { return }
        onPress(key)
    }

    private static func identifier(for key: Key) -> UInt32 {
        UInt32(Key.allCases.firstIndex(of: key)! + 1)
    }

    private static func binding(for key: Key) -> (UInt32, UInt32) {
        let option = UInt32(optionKey)
        switch key {
        case .optReturn: return (UInt32(kVK_Return), option)
        case .optDelete: return (UInt32(kVK_Delete), option)
        case .optTab: return (UInt32(kVK_Tab), option)
        case .optDown: return (UInt32(kVK_DownArrow), option)
        case .optUp: return (UInt32(kVK_UpArrow), option)
        case .optO: return (UInt32(kVK_ANSI_O), option)
        case .escape: return (UInt32(kVK_Escape), 0)
        }
    }
}
