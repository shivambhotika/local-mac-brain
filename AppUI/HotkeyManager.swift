import AppKit
import Carbon.HIToolbox

/// Global hotkey registration using Carbon Events. Default ⌥Space; conflicts are surfaced
/// so the UI can offer alternatives (PRODUCT_DECISIONS §3).
public final class HotkeyManager: @unchecked Sendable {
    public struct Hotkey: Equatable, Sendable {
        public var keyCode: UInt32
        public var modifiers: UInt32

        public static let optionSpace = Hotkey(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey))
        public static let controlOptionSpace = Hotkey(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey | controlKey))

        public var displayString: String {
            var parts: [String] = []
            if modifiers & UInt32(controlKey) != 0 { parts.append("⌃") }
            if modifiers & UInt32(optionKey) != 0 { parts.append("⌥") }
            if modifiers & UInt32(shiftKey) != 0 { parts.append("⇧") }
            if modifiers & UInt32(cmdKey) != 0 { parts.append("⌘") }
            parts.append(keyCode == UInt32(kVK_Space) ? "Space" : "Key\(keyCode)")
            return parts.joined()
        }
    }

    public enum RegistrationResult: Equatable {
        case registered
        case conflict
    }

    private var hotkeyRef: EventHotKeyRef?
    private var handler: EventHandlerRef?
    public private(set) var registeredHotkey: Hotkey?
    private let onFire: () -> Void

    public init(onFire: @escaping () -> Void) {
        self.onFire = onFire
    }

    /// Attempts to register the hotkey. `.conflict` means another app already owns it.
    public func register(_ hotkey: Hotkey) -> RegistrationResult {
        if registeredHotkey == hotkey { return .registered }

        if handler == nil {
            var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let userData = Unmanaged.passUnretained(self).toOpaque()
            InstallEventHandler(
                GetApplicationEventTarget(),
                { _, _, userData -> OSStatus in
                    guard let userData else {
                        return noErr
                    }
                    let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                    DispatchQueue.main.async {
                        manager.onFire()
                    }
                    return noErr
                },
                1,
                &eventType,
                userData,
                &handler
            )
        }

        let hotkeyID = EventHotKeyID(signature: OSType(0x4457_5345), id: 1) // 'DWSE'
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            hotkey.keyCode,
            hotkey.modifiers,
            hotkeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        guard status == noErr, let ref else {
            return .conflict
        }
        if let previous = hotkeyRef { UnregisterEventHotKey(previous) }
        hotkeyRef = ref
        registeredHotkey = hotkey
        return .registered
    }

    public func unregister() {
        if let ref = hotkeyRef {
            UnregisterEventHotKey(ref)
            hotkeyRef = nil
        }
        registeredHotkey = nil
        if let handler {
            RemoveEventHandler(handler)
            self.handler = nil
        }
    }

    deinit {
        unregister()
    }
}
