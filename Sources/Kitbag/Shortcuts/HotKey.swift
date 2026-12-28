import AppKit
import Carbon.HIToolbox

/// Keys that work in every app.
struct HotKey: Equatable {
    let code: UInt16
    let flags: NSEvent.ModifierFlags
    /// The name of the key itself, such as `C` or `F5`.
    let name: String

    static let usable: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

    var text: String {
        let signs: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        return signs.filter { flags.contains($0.0) }.map(\.1).joined() + name
    }

    /// `nil` for keys that other apps need, such as a letter or ⌘C.
    init?(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection(Self.usable), code = event.keyCode
        guard let name = Self.names[Int(code)] ?? event.charactersIgnoringModifiers?.uppercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters)), !name.isEmpty else { return nil }
        let count = [NSEvent.ModifierFlags.command, .option, .control, .shift].filter(flags.contains).count
        let isFunctionKey = name.count > 1 && name.hasPrefix("F"), isSpace = code == UInt16(kVK_Space)
        guard isFunctionKey || (count >= 2 && flags != [.shift]) || (isSpace && (flags == .option || flags == .control)) else { return nil }
        (self.code, self.flags, self.name) = (code, flags, name)
    }

    // MARK: Saving, such as `8:1572864:C`

    var saved: String { "\(code):\(flags.rawValue):\(name)" }

    init?(saved: String) {
        let parts = saved.split(separator: ":", maxSplits: 2).map(String.init)
        guard parts.count == 3, let code = UInt16(parts[0]), let flags = UInt(parts[1]) else { return nil }
        (self.code, self.flags, name) = (code, NSEvent.ModifierFlags(rawValue: flags).intersection(Self.usable), parts[2])
    }

    var carbonFlags: UInt32 {
        var result = 0
        if flags.contains(.command) { result |= cmdKey }
        if flags.contains(.option) { result |= optionKey }
        if flags.contains(.control) { result |= controlKey }
        if flags.contains(.shift) { result |= shiftKey }
        return UInt32(result)
    }

    private static let names: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_ANSI_KeypadEnter: "⌤",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
        kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    ]
}

/// Tells macOS which keys to pass on. Needs no permission, because the app never sees any other key.
final class HotKeyCenter {
    static let signature: OSType = 0x4B424147 // KBAG
    private var reference: EventHotKeyRef?
    private var hasHandler = false
    private let id: UInt32
    private let action: () -> Void

    init(id: UInt32, action: @escaping () -> Void) { (self.id, self.action) = (id, action) }

    /// Returns whether macOS accepted it. `nil` ends it.
    func use(_ key: HotKey?) -> Bool {
        if let reference { UnregisterEventHotKey(reference) }
        reference = nil
        guard let key else { return true }
        if !hasHandler {
            var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            hasHandler = InstallEventHandler(GetEventDispatcherTarget(), { _, event, context in
                var id = EventHotKeyID()
                guard let context, GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr, id.signature == HotKeyCenter.signature else { return OSStatus(eventNotHandledErr) }
                let center = Unmanaged<HotKeyCenter>.fromOpaque(context).takeUnretainedValue()
                return MainActor.assumeIsolated {
                    // Otherwise it is for another one.
                    guard id.id == center.id else { return OSStatus(eventNotHandledErr) }
                    center.action()
                    return noErr
                }
            }, 1, &kind, Unmanaged.passUnretained(self).toOpaque(), nil) == noErr
        }
        return hasHandler && RegisterEventHotKey(UInt32(key.code), key.carbonFlags, EventHotKeyID(signature: Self.signature, id: id), GetEventDispatcherTarget(), 0, &reference) == noErr
    }

    #if DEBUG
    /// What macOS sends when the keys are pressed.
    static func simulate(_ id: UInt32) {
        var event: EventRef?, id = EventHotKeyID(signature: signature, id: id)
        CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &event)
        SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &id)
        SendEventToEventTarget(event, GetEventDispatcherTarget())
    }
    #endif
}
