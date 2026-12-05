import AppKit
import Carbon.HIToolbox

public struct KeyCombo: Codable, Equatable, Sendable {
    public var keyCode: UInt32
    public var carbonModifiers: UInt32

    public init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
    }

    public init(event: NSEvent) {
        keyCode = UInt32(event.keyCode)
        var modifiers: UInt32 = 0
        if event.modifierFlags.contains(.control) { modifiers |= UInt32(controlKey) }
        if event.modifierFlags.contains(.option) { modifiers |= UInt32(optionKey) }
        if event.modifierFlags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        if event.modifierFlags.contains(.command) { modifiers |= UInt32(cmdKey) }
        carbonModifiers = modifiers
    }

    public var displayString: String {
        var result = ""
        for (mask, symbol) in [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")] {
            if carbonModifiers & UInt32(mask) != 0 { result += symbol }
        }
        return result + keySymbol
    }

    public var menuKeyEquivalent: String {
        let special: [UInt32: String] = [36: "\r", 48: "\t", 49: " ", 51: "\u{8}", 53: "\u{1b}", 123: "\u{f702}", 124: "\u{f703}", 125: "\u{f701}", 126: "\u{f700}", 117: "\u{f728}", 115: "\u{f729}", 119: "\u{f72b}", 116: "\u{f72c}", 121: "\u{f72d}"]
        return special[keyCode] ?? (keySymbol.count == 1 ? keySymbol.lowercased() : "")
    }

    public var menuModifierFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        for (mask, flag) in [(controlKey, NSEvent.ModifierFlags.control), (optionKey, .option), (shiftKey, .shift), (cmdKey, .command)] {
            if carbonModifiers & UInt32(mask) != 0 { flags.insert(flag) }
        }
        return flags
    }

    public var keySymbol: String {
        let special: [UInt32: String] = [36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 53: "⎋", 123: "←", 124: "→", 125: "↓", 126: "↑", 117: "⌦", 115: "↖", 119: "↘", 116: "⇞", 121: "⇟"]
        if let symbol = special[keyCode] { return symbol }
        if let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
           let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) {
            let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue()
            let layout = UnsafeRawPointer(CFDataGetBytePtr(data)).assumingMemoryBound(to: UCKeyboardLayout.self)
            var dead: UInt32 = 0
            var length = 0
            var chars = [UniChar](repeating: 0, count: 8)
            let status = UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, chars.count, &length, &chars)
            if status == noErr, length > 0 {
                let value = String(utf16CodeUnits: chars, count: length)
                if value.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) { return value.uppercased() }
            }
        }
        let fallback: [UInt32: String] = [0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 50: "`"]
        return fallback[keyCode] ?? "Key \(keyCode)"
    }
}

public final class HotkeyCenter {
    public static let shared = HotkeyCenter()
    private struct Entry {
        let number: UInt32
        let combo: KeyCombo
        let reference: EventHotKeyRef?
        let handler: () -> Void
    }
    private var entries: [String: Entry] = [:]
    private var nextNumber: UInt32 = 1
    private var registerOverride: ((KeyCombo) -> Bool)?
    private var unregisterOverride: ((KeyCombo) -> Void)?
    private var eventHandler: EventHandlerRef?
    private let signature: OSType = 0x50554C54
    public static var eventTarget: EventTargetRef { GetEventDispatcherTarget() }

    private init() {
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(Self.eventTarget, { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var identifier = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier)
            guard status == noErr else { return status }
            let center = Unmanaged<HotkeyCenter>.fromOpaque(context).takeUnretainedValue()
            guard identifier.signature == center.signature, let entry = center.entries.values.first(where: { $0.number == identifier.id }) else { return OSStatus(eventNotHandledErr) }
            _ = center.dispatch(combo: entry.combo)
            return noErr
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
    }

    public init(register: @escaping (KeyCombo) -> Bool, unregister: @escaping (KeyCombo) -> Void) {
        registerOverride = register; unregisterOverride = unregister
    }

    @discardableResult public func register(id: String, combo: KeyCombo, handler: @escaping () -> Void) -> Bool {
        precondition(Thread.isMainThread)
        unregister(id: id)
        guard !entries.contains(where: { $0.key != id && $0.value.combo == combo }) else { return false }
        let number = nextNumber
        nextNumber &+= 1
        if let registerOverride {
            guard registerOverride(combo) else { return false }
            entries[id] = Entry(number: number, combo: combo, reference: nil, handler: handler)
            return true
        }
        guard eventHandler != nil else { return false }
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(combo.keyCode, combo.carbonModifiers, EventHotKeyID(signature: signature, id: number), Self.eventTarget, 0, &reference)
        guard status == noErr, let reference else { return false }
        entries[id] = Entry(number: number, combo: combo, reference: reference, handler: handler)
        return true
    }

    public func unregister(id: String) {
        precondition(Thread.isMainThread)
        if let entry = entries.removeValue(forKey: id) {
            if let reference = entry.reference { UnregisterEventHotKey(reference) }
            else { unregisterOverride?(entry.combo) }
        }
    }

    @discardableResult public func dispatch(combo: KeyCombo) -> Bool {
        precondition(Thread.isMainThread)
        guard let entry = entries.values.first(where: { $0.combo == combo }) else { return false }
        entry.handler()
        return true
    }
}
