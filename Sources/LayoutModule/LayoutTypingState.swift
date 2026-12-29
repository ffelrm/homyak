import AppKit
import HomyakCore

public struct LayoutTypingState {
    public struct LearningInput {
        public let word: String
        public let tokenLength: Int
        public let closed: Bool
        public let separated: Bool
        public func matching(_ candidate: LayoutCandidate) -> Self? {
            LayoutVocabulary.key(word) == LayoutVocabulary.key(candidate.original) ? self : nil
        }
        public func ending(with stroke: LayoutStroke, language: LayoutLanguage, table: LayoutTable) -> Self? {
            let length = tokenLength + ([49, 36, 76, 48].contains(stroke.code) ? 0 : table.string([stroke], in: language).count)
            return length <= 30 ? Self(word: word, tokenLength: length, closed: true, separated: separated || [49, 36, 76, 48].contains(stroke.code)) : nil
        }
    }
    public private(set) var word = LayoutWordState()
    public private(set) var earlyPrefix: String?
    private var earlyClosed = false
    public private(set) var strokes: [LayoutStroke] = []
    public private(set) var overflowed = false
    public var mixedLayout: Bool { word.mixedLayout }
    struct MixedPrefix { let strokes: [LayoutStroke]; let language: LayoutLanguage; let original: String; let shape: LayoutWordShapeContext }
    var mixedPrefix: MixedPrefix?
    private var mixedUndo: LayoutReplacement?
    private var typoUndo: LayoutReplacement?
    private var literals: [String?] = []
    private struct ContextStroke {
        var stroke: LayoutStroke
        var language: LayoutLanguage?
        var letter: Bool
        var boundary: Bool
        var printedText: String?
        var backspaces = 0
    }
    private struct ContextPrefix {
        var value: LayoutWordContext = .empty
        var inWord = false
        mutating func append(_ item: ContextStroke) {
            guard let language = item.language else { value = .unknown; inWord = item.letter; return }
            guard item.letter else { inWord = false; return }
            let next = LayoutWordContext.language(language)
            value = inWord && value != next ? .unknown : next
            inWord = true
        }
    }
    private var contextCompacted = false
    private var contextLimitReported = false
    private var contextHistory: [ContextStroke] = []
    private var contextPrefix = ContextPrefix()
    private var terminatedContext: LayoutWordContext = .unknown
    private var runStartKnown = false
    private var terminatedStartKnown = false
    private var lastKeyDown: LayoutStroke?
    private var manualTailUndo: LayoutReplacement?
    private var caseCycle: LayoutCaseCycle?
    public var hasCaseCycle: Bool { caseCycle != nil }
    public private(set) var wordDiagnosticReported = false
    private let report: (LayoutEmptyWordReason) -> Void
    private let reportBackspace: (LayoutBackspaceDiagnostic) -> Void
    private var diagnosticBackspaces = 0
    private var distrusted = false
    private var distrustedBefore = false
    public private(set) var manualBlocked = false
    public var wordShapeContext: LayoutWordShapeContext {
        let known = mixedPrefix?.shape.startKnown ?? (!overflowed && !contextCompacted && !word.blocked && !mixedLayout && startKnown(at: contextHistory.count - word.strokes.count))
        return LayoutWordShapeContext(startKnown: known, backspaces: (mixedPrefix?.shape.backspaces ?? 0) + diagnosticBackspaces)
    }
    public init(report: @escaping (LayoutEmptyWordReason) -> Void = LayoutDiagnostics.emitReset, reportBackspace: @escaping (LayoutBackspaceDiagnostic) -> Void = LayoutDiagnostics.emitBackspace) {
        self.report = report
        self.reportBackspace = reportBackspace
    }
    private mutating func changed(_ reason: LayoutEmptyWordReason) {
        guard !wordDiagnosticReported else { return }
        wordDiagnosticReported = true
        report(reason)
    }
    public mutating func modifiersChanged(_ flags: CGEventFlags) {
        guard flags.contains(.maskSecondaryFn) else { return }
        let previous = (word: distrusted, before: distrustedBefore, manual: manualBlocked)
        reset(reason: .function)
        distrusted = previous.word
        distrustedBefore = previous.before
        manualBlocked = previous.manual
        if distrusted { word.blockPrefix() }
    }
    private mutating func reportContextLimit() {
        guard !contextLimitReported else { return }
        contextLimitReported = true
        changed(.contextLimit)
    }
    private static func modifierReason(_ flags: CGEventFlags) -> LayoutEmptyWordReason {
        if flags.contains(.maskCommand) { return .command }
        if flags.contains(.maskControl) { return .control }
        return flags.contains(.maskAlternate) ? .option : .function
    }
    private static func keyReason(_ code: UInt16) -> LayoutEmptyWordReason {
        if [36, 76].contains(code) { return .enter }
        if code == 48 { return .tab }
        if code == 53 { return .escape }
        return [123, 124, 125, 126, 115, 119, 116, 121, 117].contains(code) ? .arrow : .unsupported
    }
    @discardableResult public mutating func keyDown(_ event: CGEvent, table: LayoutTable, language: LayoutLanguage, literal: String? = nil, keepQuotes: Bool = true) -> [LayoutStroke]? {
        guard event.type == .keyDown else { return nil }
        var units = [UInt16](repeating: 0, count: 16)
        var count = 0
        event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &count, unicodeString: &units)
        let printed = count > 0 && count <= units.count ? String(decoding: units.prefix(count), as: UTF16.self) : ""
        return keyDown(UInt16(event.getIntegerValueField(.keyboardEventKeycode)), flags: event.flags, table: table, language: language, literal: literal, keepQuotes: keepQuotes, printedText: literal ?? printed)
    }
    @discardableResult public mutating func keyDown(_ code: UInt16, flags: CGEventFlags, table: LayoutTable, language: LayoutLanguage, literal: String? = nil, keepQuotes: Bool = true, printedText: String? = nil) -> [LayoutStroke]? {
        guard flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskSecondaryFn]).isEmpty else { reset(reason: Self.modifierReason(flags)); return nil }
        let stroke = LayoutStroke(code, flags: flags).preservingQuote(table: table, language: language, enabled: keepQuotes, literal: literal)
        let retainedBoundary = literal.map { text in
            !text.isEmpty && text != table.string([stroke], in: language) && text.unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.contains($0) || CharacterSet.symbols.contains($0) }
        } ?? false
        let letter = (table.isLetter(stroke) || stroke.keepsQuote) && !retainedBoundary
        let text = literal ?? table.string([stroke], in: language)
        let actualLetter = text.unicodeScalars.contains { CharacterSet.letters.contains($0) }
        let boundary = table.isBoundary(stroke) || retainedBoundary
        var prefix: [LayoutStroke] = []
        if (boundary || [49, 36, 76, 48].contains(code)), !word.strokes.isEmpty, strokes.count >= word.strokes.count {
            let first = strokes.count - word.strokes.count
            prefix = Array(strokes[prefixStart(before: first, table: table)..<first])
        }
        let previous = [36, 76, 48].contains(code) ? previousWordContext(before: contextHistory.count - word.strokes.count) : .unknown
        let previousStart = [36, 76, 48].contains(code) && startKnown(at: contextHistory.count - word.strokes.count)
        let completed = keyDown(stroke, letter: letter, neutral: table.isDigit(stroke), text: table.isText(stroke), boundary: boundary, literal: letter ? nil : text, language: language, contextLetter: actualLetter, printedText: printedText ?? text)
        if [36, 76, 48].contains(code), completed?.isEmpty == false { terminatedContext = previous; terminatedStartKnown = previousStart }
        return completed.map { $0.isEmpty ? [] : prefix + $0 }
    }
    public func commandPrefix(_ code: UInt16, flags: CGEventFlags, table: LayoutTable, language: LayoutLanguage, auto: Bool, excluded: Bool, secure: Bool) -> [LayoutStroke]? {
        guard LayoutDecision.allowed(auto: auto, excluded: excluded, secure: secure), language == .russian, !overflowed, !mixedLayout,
              flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskSecondaryFn]).isEmpty,
              let previous = strokes.last, previous == lastKeyDown, literals.last == ".",
              strokes.count == 1 || strokes[strokes.count - 2].code == 49,
              table.string([previous], in: .russian) == ".", table.string([previous], in: .english) == "/" else { return nil }
        let letter = table.string([LayoutStroke(code, flags: flags)], in: language)
        guard !letter.isEmpty, letter.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) }) else { return nil }
        return [previous]
    }
    public static func maySubstitute(_ previous: LayoutStroke?, _ next: LayoutStroke) -> Bool {
        guard let previous else { return false }
        return previous.code == 49 && next.code == 49 || previous.code == 27 && next.code == 27 && !previous.shift && !next.shift
    }
    public func maySubstitute(_ next: LayoutStroke) -> Bool { Self.maySubstitute(strokes.last, next) }
    @discardableResult public mutating func keyDown(_ stroke: LayoutStroke, letter: Bool, neutral: Bool = false, text: Bool = true, boundary: Bool = false, literal: String? = nil, language: LayoutLanguage? = nil, contextLetter: Bool? = nil, printedText: String? = nil) -> [LayoutStroke]? {
        caseCycle = nil
        manualTailUndo = nil
        mixedUndo = nil
        typoUndo = nil
        if earlyClosed && !boundary && ![49, 36, 76, 48].contains(stroke.code) { earlyPrefix = nil; earlyClosed = false }
        lastKeyDown = stroke
        if maySubstitute(stroke) { reset(reason: .substitution); return nil }
        if stroke.code == 51 {
            let wordBefore = word.strokes.count
            let removed = contextHistory.last
            let deleted: LayoutBackspaceDiagnostic.Deleted
            if let removed {
                if removed.stroke.code == 49 { deleted = .space }
                else if removed.letter { deleted = .letter }
                else if removed.boundary || removed.printedText.map({ !$0.isEmpty && $0.unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.contains($0) || CharacterSet.symbols.contains($0) } }) == true { deleted = .punct }
                else { deleted = .other }
                if removed.boundary { diagnosticBackspaces = contextHistory.dropLast().last?.backspaces ?? 0 }
                diagnosticBackspaces += 1
            } else if !strokes.isEmpty || wordBefore > 0 { diagnosticBackspaces += 1; deleted = wordBefore > 0 ? .letter : .other }
            else { deleted = .none }
            var blockedPrefix = false
            let hadWord = !word.strokes.isEmpty
            word.backspace()
            if !strokes.isEmpty { strokes.removeLast(); literals.removeLast() }
            if !contextHistory.isEmpty { contextHistory.removeLast() }
            else { contextPrefix = ContextPrefix(value: .unknown, inWord: true); runStartKnown = false }
            if word.strokes.isEmpty {
                mixedPrefix = nil
                earlyPrefix = nil
                earlyClosed = false
                if hadWord { changed(.backspace) }
                if contextCompacted || (contextHistory.last.map({ !$0.boundary }) ?? false) { reportContextLimit(); word.blockPrefix(); blockedPrefix = true }
                else if !mixedLayout { word.reset() }
            }
            distrustReturnedWord()
            if let index = contextHistory.indices.last, !contextHistory[index].boundary { contextHistory[index].backspaces = diagnosticBackspaces }
            let context: LayoutBackspaceDiagnostic.Context = contextHistory.last.map { $0.letter ? .letter : ($0.boundary ? .boundary : .none) } ?? .none
            reportBackspace(LayoutBackspaceDiagnostic(deleted: deleted, wordBefore: wordBefore, wordAfter: word.strokes.count, context: context, blockPrefix: blockedPrefix, contextLimit: blockedPrefix))
            return nil
        }
        if [49, 36, 76, 48].contains(stroke.code) || boundary {
            defer { diagnosticBackspaces = 0 }
            if distrusted {
                reset(reason: .pressAndHold)
                lastKeyDown = stroke
            }
            if earlyPrefix != nil { earlyClosed = true }
            if ![36, 76, 48].contains(stroke.code) {
                appendContext(stroke, language: language, letter: contextLetter ?? letter, boundary: true, printedText: printedText ?? literal)
            }
            mixedPrefix = nil
            let candidate = contextCompacted || word.blocked || mixedLayout ? [] : word.strokes
            if ![36, 76, 48].contains(stroke.code) {
                append(stroke, literal: literal)
                word.reset()
                wordDiagnosticReported = false
            } else { reset(reason: Self.keyReason(stroke.code)) }
            return candidate
        }
        if [53, 123, 124, 125, 126, 115, 119, 116, 121, 117].contains(stroke.code) || !text {
            reset(reason: Self.keyReason(stroke.code))
            return nil
        }
        if !distrusted { manualBlocked = false }
        appendContext(stroke, language: language, letter: contextLetter ?? letter, printedText: printedText ?? literal)
        append(stroke, literal: literal)
        if contextCompacted { reportContextLimit(); word.blockPrefix() }
        else {
            if !word.blocked, !(letter || neutral) || word.strokes.count == 64 { changed(word.strokes.count == 64 ? .overflow : .nonLetter) }
            word.append(stroke, letter: letter, neutral: neutral)
        }
        return nil
    }
    private mutating func appendContext(_ stroke: LayoutStroke, language: LayoutLanguage?, letter: Bool, boundary: Bool = false, printedText: String? = nil) {
        if contextHistory.count == 1024 {
            reportContextLimit()
            contextCompacted = true
            for item in contextHistory.prefix(512) { contextPrefix.append(item) }
            contextHistory.removeFirst(512)
        }
        contextHistory.append(ContextStroke(stroke: stroke, language: mixedLayout ? nil : language, letter: letter, boundary: boundary, printedText: printedText, backspaces: diagnosticBackspaces))
    }
    func printedWord(_ keys: [LayoutStroke]) -> String? {
        let context = contextHistory.suffix(keys.count)
        guard !keys.isEmpty, context.map(\.stroke) == keys,
              context.allSatisfy({ $0.printedText?.count == 1 }) else { return nil }
        return context.compactMap(\.printedText).joined()
    }
    private mutating func append(_ stroke: LayoutStroke, literal: String?) {
        guard !overflowed else { return }
        guard strokes.count < 512 else {
            changed(.overflow)
            strokes.removeAll()
            literals.removeAll()
            overflowed = true
            return
        }
        strokes.append(stroke)
        literals.append(literal)
    }
    public mutating func reset(reason: LayoutEmptyWordReason = .invalidated) {
        let cursorLeft = [.click, .arrow, .command, .control, .option, .function, .appSwitch, .selection, .caseHotkey, .secure,
                          .recording, .stopped, .noTable, .invalidated].contains(reason)
        let wordEnded = [.pressAndHold, .enter, .tab, .replayBoundary, .correction, .substitution].contains(reason)
        distrusted = distrusted && !cursorLeft && !wordEnded
        if cursorLeft {
            distrustedBefore = false
            manualBlocked = false
        }
        diagnosticBackspaces = 0
        caseCycle = nil
        manualTailUndo = nil
        mixedUndo = nil
        typoUndo = nil
        mixedPrefix = nil
        earlyPrefix = nil
        earlyClosed = false
        if !strokes.isEmpty || !contextHistory.isEmpty || word.blocked || mixedLayout { changed(reason) }
        wordDiagnosticReported = false
        word.reset()
        if distrusted { word.blockPrefix() }
        strokes.removeAll()
        literals.removeAll()
        contextCompacted = false
        contextLimitReported = false
        contextHistory.removeAll()
        contextPrefix = ContextPrefix()
        terminatedContext = .unknown
        runStartKnown = [.enter, .tab, .replayBoundary, .substitution].contains(reason)
        lastKeyDown = nil
        overflowed = false
    }
    public var startKnownAtCursor: Bool {
        !overflowed && !contextCompacted && !mixedLayout && !word.blocked && word.strokes.isEmpty && mixedPrefix == nil
            && (contextHistory.last.map(\.boundary) ?? runStartKnown)
    }
    public var watchesMouse: Bool {
        hasCaseCycle || manualBlocked || mixedLayout || !strokes.isEmpty || overflowed || !word.strokes.isEmpty || word.blocked || word.undo != nil || startKnownAtCursor
    }
    public mutating func distrustWord() {
        reset(reason: .pressAndHold)
        word.blockPrefix()
        distrusted = true
        distrustClosedWord()
    }
    private mutating func distrustReturnedWord() {
        if distrustedBefore, contextHistory.isEmpty { distrusted = true; manualBlocked = true }
        if distrusted { word.blockPrefix() }
    }
    public mutating func distrustClosedWord() {
        distrustedBefore = true
        manualBlocked = true
    }
    public mutating func resumeAtWordStart() {
        guard strokes.isEmpty, contextHistory.isEmpty, word.strokes.isEmpty, !word.blocked, !mixedLayout, !overflowed else { return }
        runStartKnown = true
    }
    @discardableResult public mutating func resetForLayoutSwitch(via origin: LayoutSourceOrigin, sourceAvailable: Bool = true) -> LayoutSourceChangeDiagnostic {
        let midWord = mixedLayout || !word.strokes.isEmpty
        var prefix: MixedPrefix?
        if sourceAvailable, !mixedLayout, !word.blocked, !overflowed, !contextCompacted,
           [.tis, .tisRead, .unicode].contains(origin), !word.strokes.isEmpty {
            let context = contextHistory.suffix(word.strokes.count)
            if context.map(\.stroke) == word.strokes, let language = context.first?.language, let original = printedWord(word.strokes),
               context.allSatisfy({ $0.language == language && $0.letter && !$0.boundary }) {
                prefix = MixedPrefix(strokes: word.strokes, language: language, original: original, shape: wordShapeContext)
            }
        }
        let startKnown = !midWord && (contextHistory.last.map(\.boundary) ?? runStartKnown)
        reset(reason: .layoutSwitch)
        runStartKnown = startKnown
        mixedPrefix = prefix
        if sourceAvailable && midWord { word.markMixed() }
        return LayoutSourceChangeDiagnostic(origin: origin, midWord: midWord)
    }
    public mutating func untrackedKeyDown(_ code: UInt16, flags: CGEventFlags, boundary: Bool = false, text: Bool = true) -> Bool {
        mixedPrefix = nil
        mixedUndo = nil
        typoUndo = nil
        caseCycle = nil
        manualTailUndo = nil
        if !flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskSecondaryFn]).isEmpty || [53, 123, 124, 125, 126, 115, 119, 116, 121, 117].contains(code) {
            reset(reason: !flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskSecondaryFn]).isEmpty ? Self.modifierReason(flags) : Self.keyReason(code))
            return false
        }
        if code == 51 { distrustReturnedWord(); return false }
        if boundary || [49, 36, 76, 48].contains(code) {
            let skipped = mixedLayout
            reset(reason: .replayBoundary)
            return skipped
        }
        if !text { reset(reason: .replayUnsupported) }
        return false
    }
    public mutating func replayedKeyDown(_ code: UInt16, flags: CGEventFlags, table: LayoutTable, language: LayoutLanguage, literal: String?, keepQuotes: Bool = true) -> Bool {
        let stroke = LayoutStroke(code, flags: flags).preservingQuote(table: table, language: language, enabled: keepQuotes, literal: literal)
        return untrackedKeyDown(code, flags: flags, boundary: table.isBoundary(stroke), text: table.isText(stroke))
    }
    public mutating func replayedEvent(_ event: CGEvent, table: LayoutTable, language: LayoutLanguage, literal: String?, keepQuotes: Bool = true) -> Bool {
        switch event.type {
        case .keyDown:
            return replayedKeyDown(UInt16(event.getIntegerValueField(.keyboardEventKeycode)), flags: event.flags, table: table, language: language, literal: literal, keepQuotes: keepQuotes)
        case .flagsChanged:
            modifiersChanged(event.flags)
        case .keyUp:
            break
        default:
            reset(reason: .replayOther)
        }
        return false
    }
    public mutating func corrected(_ strokes: [LayoutStroke], from language: LayoutLanguage, space: Bool) {
        word.corrected(strokes, from: language, space: space)
    }
    public mutating func correctionCompleted(_ plan: LayoutCorrection, from language: LayoutLanguage, table: LayoutTable, command: Bool = false) {
        if let fixed = plan.typoWord, let target = plan.typoLanguage {
            reset(reason: .correction)
            if [36, 76, 48].contains(plan.boundary.stroke.code) { runStartKnown = true; return }
            for stroke in fixed { keyDown(stroke.code, flags: stroke.flags, table: table, language: target) }
            var replay = LayoutBoundaryReplay()
            let closing = ([plan.boundary] + plan.tail).map { replay.rendered($0, table: table, target: target) }
            for item in closing { keyDown(item.stroke.code, flags: item.stroke.flags, table: table, language: target, literal: item.text) }
            if plan.tail.isEmpty {
                let rendered = plan.word.map { LayoutReplayStroke($0, text: table.string([$0], in: language)) }
                typoUndo = LayoutReplacement(word: plan.word, target: language, trailingSpace: false, tail: closing, renderedWord: rendered, undoesTypo: true, typoChangesLayout: true)
            }
            return
        }
        if let fixed = plan.typoWord {
            if fixed.count != plan.word.count {
                reset(reason: .correction)
                guard ![36, 76, 48].contains(plan.boundary.stroke.code) else { runStartKnown = true; return }
                for stroke in fixed { keyDown(stroke.code, flags: stroke.flags, table: table, language: language) }
                keyDown(plan.boundary.stroke.code, flags: plan.boundary.stroke.flags, table: table, language: language, literal: plan.boundary.text)
                let rendered = plan.word.map { LayoutReplayStroke($0, text: table.string([$0], in: language)) }
                typoUndo = LayoutReplacement(word: plan.word, target: language, trailingSpace: false, tail: [plan.boundary], renderedWord: rendered, undoesTypo: true, wordDeletionCount: fixed.count)
                return
            }
            guard ![36, 76, 48].contains(plan.boundary.stroke.code) else { return }
            let start = strokes.count - plan.word.count - 1
            if start >= 0, Array(strokes[start..<(start + plan.word.count)]) == plan.word {
                strokes.replaceSubrange(start..<(start + plan.word.count), with: fixed)
            }
            let contextStart = contextHistory.count - plan.word.count - 1
            if contextStart >= 0, contextHistory[contextStart..<(contextStart + plan.word.count)].map(\.stroke) == plan.word {
                for (offset, stroke) in fixed.enumerated() {
                    contextHistory[contextStart + offset] = ContextStroke(stroke: stroke, language: language, letter: true, boundary: false, printedText: table.string([stroke], in: language))
                }
            }
            let rendered = plan.word.map { LayoutReplayStroke($0, text: table.string([$0], in: language)) }
            typoUndo = LayoutReplacement(word: plan.word, target: language, trailingSpace: false, tail: [plan.boundary], renderedWord: rendered, undoesTypo: true)
            return
        }
        if let original = plan.mixedOriginal {
            reset(reason: .correction)
            if [36, 76, 48].contains(plan.boundary.stroke.code) { runStartKnown = true; return }
            for stroke in plan.word { keyDown(stroke.code, flags: stroke.flags, table: table, language: language.other) }
            for index in contextHistory.indices { contextHistory[index].language = nil }
            var replay = LayoutBoundaryReplay()
            let closing = ([plan.boundary] + plan.tail).map { replay.rendered($0, table: table, target: language.other) }
            for item in closing { keyDown(item.stroke.code, flags: item.stroke.flags, table: table, language: language.other, literal: item.text) }
            if plan.tail.isEmpty {
                let rendered = zip(plan.word, original.map(String.init)).map { LayoutReplayStroke($0.0, text: $0.1) }
                mixedUndo = LayoutReplacement(word: plan.word, target: language.other, trailingSpace: false, tail: closing, renderedWord: rendered)
            }
            return
        }
        let start = strokes.count - plan.word.count - 1 - plan.tail.count
        updateLiterals(plan.word, start: start, target: language.other, table: table)
        if start >= 0, start + plan.word.count <= strokes.count,
           Array(strokes[start..<(start + plan.word.count)]) == plan.word {
            for (offset, item) in plan.wordSuffix.enumerated() {
                let position = start + plan.word.count - plan.wordSuffix.count + offset
                literals[position] = item.text
            }
        }
        let contextStart = contextHistory.count - plan.word.count - 1 - plan.tail.count
        if updateContext(plan.word, start: contextStart, target: language.other, table: table) {
            for (offset, item) in plan.wordSuffix.enumerated() {
                let position = contextStart + plan.word.count - plan.wordSuffix.count + offset
                contextHistory[position].language = language
                contextHistory[position].printedText = item.text
                contextHistory[position].letter = (item.text ?? "").unicodeScalars.contains { CharacterSet.letters.contains($0) }
                contextHistory[position].boundary = !item.stroke.keepsQuote && !(item.text ?? "").isEmpty && (item.text ?? "").unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.contains($0) || CharacterSet.symbols.contains($0) }
            }
            for (offset, item) in plan.tail.enumerated() where item.text == nil {
                let position = contextStart + plan.word.count + 1 + offset
                contextHistory[position].language = language.other
                contextHistory[position].printedText = table.string([item.stroke], in: language.other)
                contextHistory[position].letter = table.string([item.stroke], in: language.other).unicodeScalars.contains { CharacterSet.letters.contains($0) }
            }
        }
        updateBoundaries([plan.boundary] + plan.tail, start: start + plan.word.count, contextStart: contextStart + plan.word.count, target: language.other, table: table, skippingFirst: command)
        if plan.tail.isEmpty {
            if command { word.commandCorrected(plan.word, letter: plan.boundary.stroke, from: language) }
            else { word.corrected(plan.word, from: language, space: plan.boundary.stroke.code == 49) }
        } else {
            var replay = LayoutBoundaryReplay()
            var active = LayoutTypingState(report: { _ in })
            for item in [plan.boundary] + plan.tail {
                let rendered = replay.rendered(item, table: table, target: language.other)
                active.keyDown(item.stroke.code, flags: item.stroke.flags, table: table, language: language.other, literal: rendered.text, keepQuotes: item.stroke.keepsQuote)
            }
            word = active.word
        }
    }
    private mutating func updateLiterals(_ converted: [LayoutStroke], start: Int, target: LayoutLanguage, table: LayoutTable) {
        guard start >= 0, start + converted.count <= strokes.count,
              Array(strokes[start..<(start + converted.count)]) == converted else { changed(.historyMismatch); return }
        for (offset, stroke) in converted.enumerated() {
            literals[start + offset] = table.isLetter(stroke) ? nil : table.string([stroke], in: target)
        }
    }
    private mutating func updateBoundaries(_ items: [LayoutReplayStroke], start: Int, contextStart: Int, target: LayoutLanguage, table: LayoutTable, skippingFirst: Bool = false) {
        let matches = start >= 0 && start + items.count <= strokes.count && Array(strokes[start..<(start + items.count)]) == items.map(\.stroke)
        let contextMatches = contextStart >= 0 && contextStart + items.count <= contextHistory.count && contextHistory[contextStart..<(contextStart + items.count)].map(\.stroke) == items.map(\.stroke)
        var replay = LayoutBoundaryReplay()
        for (offset, item) in items.enumerated() {
            let rendered = replay.rendered(item, table: table, target: target)
            if replay.adjacent, !item.stroke.keepsQuote, !skippingFirst || offset > 0 {
                if matches { literals[start + offset] = rendered.text }
                if contextMatches {
                    contextHistory[contextStart + offset].letter = false
                    contextHistory[contextStart + offset].boundary = true
                    contextHistory[contextStart + offset].printedText = rendered.text
                }
            }
        }
    }
    @discardableResult private mutating func updateContext(_ converted: [LayoutStroke], start: Int, target: LayoutLanguage, table: LayoutTable) -> Bool {
        guard start >= 0, start + converted.count <= contextHistory.count,
              contextHistory[start..<(start + converted.count)].map(\.stroke) == converted else { changed(.contextMismatch); return false }
        for (offset, stroke) in converted.enumerated() {
            if contextHistory[start + offset].language != nil { contextHistory[start + offset].language = target }
            contextHistory[start + offset].letter = table.string([stroke], in: target).unicodeScalars.contains { CharacterSet.letters.contains($0) }
            contextHistory[start + offset].printedText = table.string([stroke], in: target)
            contextHistory[start + offset].boundary = stroke.code == 49 || table.isBoundary(stroke)
        }
        return true
    }
    public func correction(word: [LayoutStroke], boundary: LayoutReplayStroke, now: TimeInterval) -> LayoutCorrection {
        let plan = LayoutCorrection(word: word, boundary: boundary, now: now)
        return LayoutCorrection(word: word, boundary: boundary, now: now, previousContext: previousWordContext(before: plan), startKnown: wordStartKnown(before: plan))
    }
    public func wordStartKnown(before plan: LayoutCorrection) -> Bool {
        if [36, 76, 48].contains(plan.boundary.stroke.code) { return terminatedStartKnown }
        let start = contextHistory.count - plan.word.count - 1 - plan.tail.count
        guard start >= 0, start + plan.word.count < contextHistory.count,
              contextHistory[start..<(start + plan.word.count)].map(\.stroke) == plan.word else { return false }
        return startKnown(at: start)
    }
    private func startKnown(at index: Int) -> Bool {
        guard index >= 0, index <= contextHistory.count else { return false }
        return index == 0 ? runStartKnown : contextHistory[index - 1].boundary
    }
    public func previousWordContext(before plan: LayoutCorrection) -> LayoutWordContext {
        if let context = plan.previousContext { return context }
        if [36, 76, 48].contains(plan.boundary.stroke.code) { return terminatedContext }
        let start = contextHistory.count - plan.word.count - 1 - plan.tail.count
        guard start >= 0, start + plan.word.count < contextHistory.count,
              contextHistory[start..<(start + plan.word.count)].map(\.stroke) == plan.word else { return .unknown }
        return previousWordContext(before: start)
    }
    private func previousWordContext(before index: Int) -> LayoutWordContext {
        guard index >= 0, index <= contextHistory.count else { return .unknown }
        var prefix = contextPrefix
        for item in contextHistory.prefix(index) { prefix.append(item) }
        return prefix.value
    }
    private func prefixStart(before index: Int, table: LayoutTable) -> Int {
        var first = index
        while first > 0 && (table.isBoundary(strokes[first - 1]) || strokes[first - 1].keepsQuote) { first -= 1 }
        return first == 0 || strokes[first - 1].code == 49 ? first : index
    }
    public func manualReplacement(current: LayoutLanguage, table: LayoutTable, vocabulary: LayoutVocabulary? = nil, known: ((String, LayoutLanguage) -> Bool)? = nil) -> LayoutReplacement? {
        guard !manualBlocked else { return nil }
        if let typoUndo, (typoUndo.typoChangesLayout ? typoUndo.target.other : typoUndo.target) == current { return typoUndo.tagged(.typoUndo) }
        if let mixedUndo, mixedUndo.target == current { return mixedUndo.tagged(.mixedUndo) }
        if let manualTailUndo, manualTailUndo.target == current { return manualTailUndo.tagged(.manualTailUndo) }
        if let undo = word.undo {
            let end = strokes.count - (undo.space ? 1 : 0)
            var first = end
            while first > 0, literals[first - 1] != nil, table.isLetter(strokes[first - 1]) { first -= 1 }
            if first < end, end - first < undo.strokes.count {
                let tail = (first..<strokes.count).map { LayoutReplayStroke(strokes[$0], text: literals[$0] ?? table.string([strokes[$0]], in: current)) }
                return LayoutReplacement(word: Array(undo.strokes.dropLast(end - first)), target: undo.language, trailingSpace: false, tail: tail).tagged(.undo)
            }
            return LayoutReplacement(word: undo.strokes, target: undo.language, trailingSpace: undo.space).tagged(.undo)
        }
        if let known, !overflowed, !mixedLayout, !word.blocked, let last = strokes.last,
           literals[strokes.count - 1] == nil {
            let punctuation = table.string([last], in: current.other)
            let lastText = table.string([last], in: current)
            if lastText.count == 1, lastText.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) }),
               punctuation.count == 1, punctuation.unicodeScalars.allSatisfy({ CharacterSet.punctuationCharacters.contains($0) }) {
                var first = strokes.count - 1
                while first > 0 {
                    let stroke = strokes[first - 1]
                    let text = table.string([stroke], in: current)
                    guard literals[first - 1] == nil || table.isDigit(stroke) && literals[first - 1] == text,
                          text.count == 1, table.isDigit(stroke) || text.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) }) else { break }
                    first -= 1
                }
                let original = table.string(Array(strokes[first...]), in: current)
                let prefix = String(original.dropLast())
                if !prefix.isEmpty, vocabulary?.action(for: original) == nil, !known(original.lowercased(), current),
                   vocabulary?.action(for: prefix) != .convert,
                   vocabulary?.action(for: prefix) == .keep || known(prefix.lowercased(), current) {
                    return LayoutReplacement(word: [last], target: current, trailingSpace: false, replacementText: punctuation).tagged(.punctuation)
                }
            }
        }
        let suffix = strokes[(strokes.lastIndex(where: { $0.code == 49 }).map { $0 + 1 } ?? 0)...]
        let symbols = suffix.map { LayoutStroke($0.code, flags: $0.flags) }
        if !symbols.isEmpty, suffix.allSatisfy({ table.string([$0], in: current) == (current == .russian ? "\"" : "@") }),
           symbols.allSatisfy({ table.string([$0], in: .russian) == "\"" && table.string([$0], in: .english) == "@" }) {
            return LayoutReplacement(word: symbols, target: current.other, trailingSpace: false, translatesQuotes: true).tagged(.quotes)
        }
        if suffix.contains(where: { table.isBoundary($0) }) && suffix.allSatisfy({ table.isBoundary($0) || $0.keepsQuote }) {
            return LayoutReplacement(word: Array(suffix), target: current.other, trailingSpace: false).tagged(.boundaries)
        }
        guard var last = strokes.indices.last(where: { table.isLetter(strokes[$0]) && literals[$0] == nil }) else { return nil }
        var first = last
        while first > 0 && (table.isLetter(strokes[first - 1]) && literals[first - 1] == nil || table.isDigit(strokes[first - 1]) || strokes[first - 1].keepsQuote) { first -= 1 }
        while last + 1 < strokes.count && (table.isDigit(strokes[last + 1]) || strokes[last + 1].keepsQuote) { last += 1 }
        first = prefixStart(before: first, table: table)
        var tail = ((last + 1)..<strokes.count).map { LayoutReplayStroke(strokes[$0], text: literals[$0] ?? table.string([strokes[$0]], in: current)) }
        var converted = Array(strokes[first...last])
        if let known {
            let suffix = LayoutDecision.conversion(converted, current: current, table: table, vocabulary: vocabulary, known: known).suffix
            converted.removeLast(suffix.count)
            tail = suffix + tail
        }
        return LayoutReplacement(word: converted, target: current.other, trailingSpace: false, tail: tail)
    }
    public func learningToken(current: LayoutLanguage, table: LayoutTable) -> String? {
        guard !overflowed, !strokes.isEmpty else { return nil }
        var end = strokes.count
        if strokes[end - 1].code == 49 { end -= 1 }
        guard end > 0 else { return nil }
        let start = strokes[..<end].lastIndex(where: { $0.code == 49 }).map { $0 + 1 } ?? 0
        return (start..<end).map { literals[$0] ?? table.string([strokes[$0]], in: current) }.joined()
    }
    public func learningInput(current: LayoutLanguage, table: LayoutTable) -> LearningInput? {
        guard mixedUndo == nil, manualTailUndo == nil, !mixedLayout, let token = learningToken(current: current, table: table), token.count <= 30,
              let replacement = manualReplacement(current: current, table: table),
              replacement.tail.allSatisfy({ table.isBoundary($0.stroke) || $0.stroke.keepsQuote || $0.stroke.code == 49 }) else { return nil }
        var end = strokes.count
        if strokes.last?.code == 49 { end -= 1 }
        let start = strokes[..<end].lastIndex(where: { $0.code == 49 }).map { $0 + 1 } ?? 0
        let contextStart = contextHistory.count - strokes.count + start
        let contextEnd = contextHistory.count - strokes.count + end
        guard contextStart >= 0, contextEnd <= contextHistory.count,
              contextHistory[contextStart..<contextEnd].map(\.stroke) == Array(strokes[start..<end]),
              contextHistory[contextStart..<contextEnd].allSatisfy({ $0.language != nil }) else { return nil }
        let covered = table.string(replacement.word, in: current) + replacement.tail.map { $0.text ?? table.string([$0.stroke], in: current) }.joined()
        guard covered.trimmingCharacters(in: .whitespaces) == token else { return nil }
        let word = table.string(LayoutDecision.wordStrokes(replacement.word, table: table), in: current)
        guard LayoutVocabulary.learnable(word) else { return nil }
        return LearningInput(word: word, tokenLength: token.count, closed: replacement.trailingSpace || !replacement.tail.isEmpty, separated: replacement.trailingSpace || replacement.tail.contains { [49, 36, 76, 48].contains($0.stroke.code) })
    }
    public mutating func manualCompleted(_ replacement: LayoutReplacement, table: LayoutTable, keepQuotes: Bool = true) {
        if replacement.renderedWord != nil { reset(reason: .correction); return }
        caseCycle = nil
        earlyPrefix = nil
        earlyClosed = false
        if let text = replacement.replacementText {
            guard let last = strokes.last, replacement.word == [last] else { reset(reason: .historyMismatch); return }
            let previous = literals[strokes.count - 1] ?? table.string([last], in: replacement.target)
            manualTailUndo = LayoutReplacement(word: [last], target: replacement.target, trailingSpace: false, replacementText: previous)
            literals[strokes.count - 1] = text == table.string([last], in: replacement.target) ? nil : text
            if let context = contextHistory.last, context.stroke == last {
                let letter = text.unicodeScalars.contains { CharacterSet.letters.contains($0) }
                contextHistory[contextHistory.count - 1] = ContextStroke(stroke: last, language: context.language, letter: letter, boundary: !letter, printedText: text)
            }
            word.reset()
            return
        }
        manualTailUndo = nil
        let start = strokes.count - replacement.word.count - replacement.tail.count - (replacement.trailingSpace ? 1 : 0)
        let contextStart = contextHistory.count - replacement.word.count - replacement.tail.count - (replacement.trailingSpace ? 1 : 0)
        if replacement.translatesQuotes {
            if start >= 0, start + replacement.word.count <= strokes.count,
               strokes[start..<(start + replacement.word.count)].map({ LayoutStroke($0.code, flags: $0.flags) }) == replacement.word {
                let restored = strokes[start..<(start + replacement.word.count)].map { stroke in
                    stroke.preservingQuote(table: table, language: replacement.target, enabled: keepQuotes, literal: table.string([LayoutStroke(stroke.code, flags: stroke.flags)], in: replacement.target))
                }
                strokes.replaceSubrange(start..<(start + replacement.word.count), with: restored)
                updateLiterals(restored, start: start, target: replacement.target, table: table)
                if contextStart >= 0, contextStart + restored.count <= contextHistory.count,
                   contextHistory[contextStart..<(contextStart + restored.count)].map({ LayoutStroke($0.stroke.code, flags: $0.stroke.flags) }) == replacement.word {
                    for (offset, stroke) in restored.enumerated() { contextHistory[contextStart + offset].stroke = stroke }
                    updateContext(restored, start: contextStart, target: replacement.target, table: table)
                }
            }
        } else {
            updateLiterals(replacement.word, start: start, target: replacement.target, table: table)
            updateContext(replacement.word, start: contextStart, target: replacement.target, table: table)
        }
        if !replacement.trailingSpace {
            updateBoundaries(replacement.tail, start: start + replacement.word.count, contextStart: contextStart + replacement.word.count, target: replacement.target, table: table)
        }
        word.reset()
    }
    public mutating func resetCaseCycle() { caseCycle = nil }
    public func nextCaseChange(current: LayoutLanguage, table: LayoutTable) -> LayoutCaseChange? {
        if let caseCycle { return caseCycle.next() }
        guard !overflowed, !mixedLayout, !contextCompacted, !strokes.isEmpty else { return nil }
        func text(at index: Int) -> String { literals[index] ?? table.string([strokes[index]], in: current) }
        func isWord(_ text: String) -> Bool {
            !text.isEmpty && text.unicodeScalars.allSatisfy { CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0) }
        }
        var end = strokes.count
        var tail = ""
        if !isWord(text(at: end - 1)) {
            let boundary = text(at: end - 1)
            guard boundary.count == 1, boundary == " " || boundary.unicodeScalars.allSatisfy({
                CharacterSet.punctuationCharacters.contains($0) || CharacterSet.symbols.contains($0)
            }) else { return nil }
            tail = boundary
            end -= 1
        }
        var start = end
        while start > 0 && isWord(text(at: start - 1)) { start -= 1 }
        guard start < end, end - start <= 64 else { return nil }
        let word = (start..<end).map { text(at: $0) }.joined()
        guard word.contains(where: { $0.isLetter }) else { return nil }
        return LayoutCaseCycle(text: word, tail: tail, trackedWord: true).next()
    }
    public func selectionCaseChange(_ text: String) -> LayoutCaseChange {
        LayoutCaseCycle(text: text, trackedWord: false).next()
    }
    public mutating func caseCompleted(_ change: LayoutCaseChange, current: LayoutLanguage, table: LayoutTable) {
        reset(reason: .caseHotkey)
        if change.cycle.trackedWord, let keys = table.strokes(for: change.text + change.tail, in: current) {
            for stroke in keys {
                keyDown(stroke.code, flags: stroke.flags, table: table, language: current)
            }
        }
        caseCycle = change.cycle
    }
    public var earlyWord: [LayoutStroke] {
        guard earlyPrefix == nil, !word.blocked, !mixedLayout, !overflowed, !word.strokes.isEmpty else { return [] }
        let start = strokes.count - word.strokes.count
        guard start >= 0, start == 0 || strokes[start - 1].code == 49 else { return [] }
        return word.strokes
    }
    public mutating func earlyCompleted(_ prefix: String, from source: LayoutLanguage, table: LayoutTable) {
        let active = word.strokes
        updateLiterals(active, start: strokes.count - active.count, target: source.other, table: table)
        updateContext(active, start: contextHistory.count - active.count, target: source.other, table: table)
        earlyPrefix = prefix
        earlyClosed = false
    }
}
