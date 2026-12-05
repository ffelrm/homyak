import AppKit
import LayoutModule

func layoutUnicodeChecks(table: LayoutTable) throws {
    for (physical, flags, expected): (String, CGEventFlags, String) in [
        ("f", [], "а"), ("ghbdtn", [], "привет"),
        ("ghbdtn", .maskAlphaShift, "ПРИВЕТ"), ("ghbdtn", .maskShift, "ПРИВЕТ"),
        ("Ghbdtn", [], "Привет"), ("ghbdtn", [.maskAlphaShift, .maskShift], "ПРИВЕТ")
    ] {
        let keys = try require(table.strokes(for: physical, in: .english))
        let word = keys.map { flags.isEmpty ? $0 : LayoutStroke($0.code, flags: flags) }
        let original = table.string(word, in: .english)
        for keycodeOnly in [false, true] {
            for late in [false, true] {
                var plan = LayoutCorrection(word: word, boundary: LayoutReplayStroke(LayoutStroke(49), text: " "), now: 0)
                var visible = "left " + original
                if late { check(plan.release(now: 0.06)); visible += " " }
                var selected = false
                var received: [LayoutReplayStroke] = []
                check(plan.perform(table: table, target: .russian, select: { selected = true; return true }, send: { item in
                    check(selected)
                    received.append(item)
                    if item.stroke.code == 51 { visible.removeLast() }
                    else { visible += keycodeOnly ? table.string([item.stroke], in: .english) : (item.text ?? table.string([item.stroke], in: .english)) }
                    return true
                }))
                if !late { visible += " " }
                expectEqual(visible, "left " + (keycodeOnly ? original : expected) + " ")
                let letters = received.filter { $0.stroke.code != 51 && $0.stroke.code != 49 }
                expectEqual(letters.map(\.stroke), word)
                expectEqual(letters.compactMap(\.text).joined(), expected)
            }
            var state = LayoutTypingState()
            for key in word { state.keyDown(key.code, flags: key.flags, table: table, language: .english) }
            var language = LayoutLanguage.english
            var visible = "left " + original
            for result in [expected, original] {
                let replacement = try require(state.manualReplacement(current: language, table: table))
                var received: [LayoutStroke] = []
                check(replacement.perform(table: table, select: { language = $0; return true }, send: { key in
                    if key.code == 51 { visible.removeLast() }
                    else { visible += table.string([key], in: .english) }
                    return true
                }, sendText: { stroke, text in
                    received.append(stroke)
                    visible += keycodeOnly ? table.string([stroke], in: .english) : text
                    return true
                }))
                expectEqual(received, word)
                state.manualCompleted(replacement, table: table)
                expectEqual(visible, "left " + (keycodeOnly ? original : result))
            }
            expectEqual(language, .english)
        }
        for stroke in word {
            let text = table.string([stroke], in: .russian)
            for down in [true, false] {
                let event = try require(LayoutReplayStroke(stroke, text: text).event(keyDown: down))
                expectEqual(event.getIntegerValueField(.eventSourceUserData), LayoutModule.eventTag)
                expectEqual(event.type, down ? .keyDown : .keyUp)
                expectEqual(event.getIntegerValueField(.keyboardEventKeycode), Int64(stroke.code))
                expectEqual(LayoutStroke(stroke.code, flags: event.flags), stroke)
                var length = 0
                var units = [UInt16](repeating: 0, count: 8)
                event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &length, unicodeString: &units)
                expectEqual(String(decoding: units.prefix(length), as: UTF16.self), text)
            }
        }
    }
    let word = try require(table.strokes(for: "ghbdtn", in: .english))
    for failAt in 1...(word.count * 2) {
        var calls = 0
        let send = { () -> Bool in calls += 1; return calls != failAt }
        check(!LayoutReplacement(word: word, target: .russian, trailingSpace: false).perform(table: table,
            select: { _ in true }, send: { _ in send() }, sendText: { _, _ in send() }))
        expectEqual(calls, failAt)
    }
    for failure in LayoutReplayFailure.allCases {
        expectEqual(failure.toggleEvent.rawValue, "toggle: failed " + failure.rawValue)
        expectEqual(failure.correctionEvent.rawValue, "correction: failed " + failure.rawValue)
    }
    expectEqual(LayoutLogEvent.toggleApplied.rawValue, "toggle: applied")
}
