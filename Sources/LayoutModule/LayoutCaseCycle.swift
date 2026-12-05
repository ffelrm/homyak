import AppKit
import Carbon.HIToolbox
import HomyakCore

public enum LayoutCaseShortcut {
    public static func matches(code: UInt16, flags: CGEventFlags, combo: KeyCombo) -> Bool {
        var modifiers: UInt32 = 0
        for (flag, mask) in [(CGEventFlags.maskControl, controlKey), (.maskAlternate, optionKey), (.maskShift, shiftKey), (.maskCommand, cmdKey)] {
            if flags.contains(flag) { modifiers |= UInt32(mask) }
        }
        return UInt32(code) == combo.keyCode && modifiers == combo.carbonModifiers && !flags.contains(.maskSecondaryFn)
    }
}

struct LayoutCaseCycle {
    let original: String
    var current: String
    let tail: String
    let trackedWord: Bool
    var step = 0
    init(text: String, tail: String = "", trackedWord: Bool) {
        original = text
        current = text
        self.tail = tail
        self.trackedWord = trackedWord
    }
    func next() -> LayoutCaseChange {
        var next = self
        for _ in 0..<4 {
            let candidate: String
            switch next.step {
            case 0: candidate = LayoutDecision.invertedCase(original)
            case 1:
                var firstLetter = true
                candidate = original.map { character in
                    guard character.isLetter else { return String(character) }
                    defer { firstLetter = false }
                    return firstLetter ? String(character).uppercased() : String(character).lowercased()
                }.joined()
            case 2: candidate = original.lowercased()
            default: candidate = original
            }
            next.step = (next.step + 1) % 4
            if candidate != current {
                next.current = candidate
                break
            }
        }
        return LayoutCaseChange(before: current, cycle: next)
    }
}

public struct LayoutCaseChange {
    public let before: String
    let cycle: LayoutCaseCycle
    public var text: String { cycle.current }
    public var tail: String { cycle.tail }
    @discardableResult public func perform(send: (UInt16, String?) -> Bool) -> Bool {
        guard before != text else { return true }
        for _ in 0..<(before.count + tail.count) {
            if !send(51, nil) { return false }
        }
        for character in text + tail {
            let code: UInt16 = character == "\n" || character == "\r\n" || character == "\r" ? 36 : character == "\t" ? 48 : 0
            if !send(code, String(character)) { return false }
        }
        return true
    }
}
