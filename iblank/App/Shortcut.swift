import AppKit
import Carbon.HIToolbox

struct Shortcut: Codable, Equatable {
    var key: UInt32
    var modifiers: UInt32
    var label: String

    static let standard = Shortcut(key: UInt32(kVK_Space), modifiers: UInt32(cmdKey), label: "空格")

    var display: String {
        var value = ""
        if modifiers & UInt32(controlKey) != 0 { value += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { value += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { value += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { value += "⌘" }
        return value + " " + label
    }

    init(key: UInt32, modifiers: UInt32, label: String) {
        self.key = key
        self.modifiers = modifiers
        self.label = label
    }

    init?(event: NSEvent) {
        var flags: UInt32 = 0
        if event.modifierFlags.contains(.control) { flags |= UInt32(controlKey) }
        if event.modifierFlags.contains(.option) { flags |= UInt32(optionKey) }
        if event.modifierFlags.contains(.command) { flags |= UInt32(cmdKey) }
        guard flags != 0 else { return nil }
        if event.modifierFlags.contains(.shift) { flags |= UInt32(shiftKey) }
        let isSpace = event.keyCode == kVK_Space
        let name = event.charactersIgnoringModifiers?.uppercased() ?? ""
        guard isSpace || (name.count == 1 && name.allSatisfy { $0.isNumber || $0.isLetter }) else { return nil }
        self.init(key: UInt32(event.keyCode), modifiers: flags, label: isSpace ? "空格" : name)
    }
}

final class GlobalShortcut {
    private var handler: EventHandlerRef?
    private var registration: EventHotKeyRef?
    private var serial: UInt32 = 0
    private(set) var current: Shortcut?
    private(set) var isShared = false
    var onPress: (() -> Void)?

    init() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            let receiver = Unmanaged<GlobalShortcut>.fromOpaque(context).takeUnretainedValue()
            var key = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                     EventParamType(typeEventHotKeyID), nil,
                                     MemoryLayout<EventHotKeyID>.size, nil, &key)
            guard status == noErr, key.signature == 0x69426C6B, key.id == receiver.serial else {
                return OSStatus(eventNotHandledErr)
            }
            receiver.onPress?()
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    private func systemEnabled(_ shortcut: Shortcut) -> Bool? {
        var array: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&array) == noErr,
              let entries = array?.takeRetainedValue() as? [[String: Any]] else { return nil }
        let matches = entries.filter {
            ($0[kHISymbolicHotKeyCode] as? UInt32) == shortcut.key &&
            ($0[kHISymbolicHotKeyModifiers] as? UInt32) == shortcut.modifiers
        }
        guard !matches.isEmpty else { return nil }
        return matches.contains { ($0[kHISymbolicHotKeyEnabled] as? Bool) == true }
    }

    func bind(_ shortcut: Shortcut) -> Bool {
        if current == shortcut { return true }
        guard handler != nil else { return false }
        let enabled = systemEnabled(shortcut)
        guard enabled != true else { return false }
        let id = EventHotKeyID(signature: 0x69426C6B, id: serial &+ 1)
        var result: EventHotKeyRef?
        func register(_ options: UInt32) -> Bool {
            RegisterEventHotKey(shortcut.key, shortcut.modifiers, id, GetApplicationEventTarget(),
                                options, &result) == noErr
        }
        // macOS 26 关闭聚焦后仍可能占用独占槽位。仅对确认关闭的系统组合键尝试共享。
        let exclusive = register(UInt32(kEventHotKeyExclusive))
        guard exclusive || (enabled == false && register(0)), let result else { return false }
        if let old = registration { UnregisterEventHotKey(old) }
        registration = result
        serial = id.id
        current = shortcut
        isShared = !exclusive
        return true
    }

    deinit {
        if let registration { UnregisterEventHotKey(registration) }
        if let handler { RemoveEventHandler(handler) }
    }
}
