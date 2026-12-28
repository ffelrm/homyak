import Foundation
import CoreGraphics
import os
import HomyakCore

public enum LayoutLogEvent: String, CaseIterable {
    case tapCreated = "tap created"
    case tapPermission = "tap failed: permissions"
    case tapCreation = "tap failed: creation"
    case tapEnable = "tap failed: enable"
    case tapSource = "tap failed: run loop source"
    case tapTimeout = "tap disabled: timeout"
    case tapUser = "tap disabled: user"
    case tapEnabled = "tap re-enabled"
    case recording = "module inactive: recording"
    case secure = "module inactive: secure input"
    case unknownLayout = "module inactive: unknown layout"
    case noTable = "module inactive: no table"
    case noDictionaries = "module inactive: no dictionaries"
    case click = "run reset: click"
    case arrow = "run reset: arrow"
    case enter = "run reset: return"
    case tab = "run reset: tab"
    case escape = "run reset: escape"
    case command = "run reset: command"
    case control = "run reset: control"
    case appSwitch = "run reset: app switch"
    case resumeAfterCommandTab = "run resume: command tab"
    case layoutSwitch = "run reset: layout switch"
    case mixedLayout = "boundary: skip mixed layout"
    case secureReset = "run reset: secure"
    case limit = "run reset: limit"
    case appChanged = "cancelled: app changed"
    case heldDeliveryRefused = "held input: delivery refused"
    case substitution = "run reset: possible substitution"
    case correctionSubstitution = "correction: cancelled possible substitution"
    case unsupported = "run reset: unsupported input"
    case emptyWord = "boundary: skip empty word"
    case blockedWord = "boundary: skip blocked word"
    case ineligible = "boundary: skip ineligible form"
    case excluded = "boundary: skip excluded app"
    case autoOff = "boundary: skip auto off"
    case dictionaryNo = "boundary: skip dictionary no"
    case dictionaryOriginalWord = "boundary: skip typed text is a word"
    case dictionaryAlternateUnknown = "boundary: skip other layout not a word"
    case convert = "boundary: convert"
    case convertMixedPrefix = "convert mixed prefix"
    case convertByLetters = "convert by letters"
    case earlySwitch = "early switch"
    case typoFix = "typo fix"
    case typoAmbiguous = "skip typo: ambiguous"
    case typoRetyped = "skip typo: repeated letter after backspace"
    case convertByPairList = "convert by pair list"
    case correctionMainBusy = "correction: released main busy"
    case pairListPreviousEnglish = "skip pair list: previous english"
    case pairListUnknownContext = "skip pair list: unknown context"
    case released = "correction: released late"
    case applied = "correction: applied"
    case correctionApp = "correction: cancelled app changed"
    case correctionLayout = "correction: cancelled layout changed by user"
    case correctionSecure = "correction: cancelled secure input"
    case correctionStale = "correction: cancelled stale"
    case correctionInput = "correction: cancelled input changed"
    case correctionBoundary = "correction: cancelled boundary or limit"
    case correctionWatchdog = "correction: cancelled watchdog"
    case toggleFailedStale = "toggle: failed stale operation"
    case toggleFailedGeneration = "toggle: failed generation"
    case toggleFailedApp = "toggle: failed app changed"
    case toggleFailedLayout = "toggle: failed layout mismatch"
    case toggleFailedSelect = "toggle: failed select"
    case toggleFailedSend = "toggle: failed send"
    case toggleFailedSecure = "toggle: failed secure"
    case correctionFailedStale = "correction: failed stale operation"
    case correctionFailedGeneration = "correction: failed generation"
    case correctionFailedApp = "correction: failed app changed"
    case correctionFailedLayout = "correction: failed layout mismatch"
    case correctionFailedSelect = "correction: failed select"
    case correctionFailedSend = "correction: failed send"
    case correctionFailedSecure = "correction: failed secure"
    case toggleApplied = "toggle: applied"
    case optionTap = "option tap"
    case undo = "option: undo autocorrect"
    case toggle = "option: toggle word"
    case selection = "option: selection"
    case busy = "option: ignored busy"
    case empty = "option: ignored empty"
    case otherModifier = "option: ignored other modifier"
    case notSingle = "option: ignored not single"
    case noChange = "selection: no change"
    case converted = "selection: converted"
    case selectionContext = "selection: cancelled context changed"
    case selectionClipboard = "selection: cancelled clipboard changed"
    case selectionUnavailable = "selection: cancelled clipboard unavailable"
    case selectionText = "selection: cancelled protected or unsupported text"
    case selectionTimeout = "selection: cancelled timeout"
    case selectionSend = "selection: cancelled send failed"
    case selectionWrite = "selection: cancelled write failed"
    case selectionWatchdog = "selection: cancelled watchdog"
    case watchdog = "busy cleared by watchdog"
}

public enum LayoutCorrectionKind: String, CaseIterable {
    case typo, layout, pair, mixed, early, command
}

public enum LayoutToggleBranch: String {
    case undo, typoUndo, mixedUndo, manualTailUndo, punctuation, quotes, boundaries, word
}

public struct LayoutWordShapeContext {
    public let startKnown: Bool
    public let backspaces: Int
    public init(startKnown: Bool, backspaces: Int) {
        self.startKnown = startKnown
        self.backspaces = backspaces
    }
}

public struct LayoutBackspaceDiagnostic {
    public enum Deleted: String { case letter, space, punct, other, none }
    public enum Context: String { case letter, boundary, none }
    public let deleted: Deleted
    public let wordBefore: Int
    public let wordAfter: Int
    public let context: Context
    public let blockPrefix: Bool
    public let contextLimit: Bool
    public var message: String {
        "backspace: deleted=\(deleted.rawValue) wordBefore=\(wordBefore) wordAfter=\(wordAfter) context=\(context.rawValue) blockPrefix=\(blockPrefix) contextLimit=\(contextLimit)"
    }
}

public struct LayoutRepeatDiagnostic {
    public static let shortestDelay: TimeInterval = 0.2
    private var pressed: (code: UInt16, time: TimeInterval)?
    private var reported = false
    public init() {}
    public mutating func keyDown(code: UInt16, autorepeat: Bool, now: TimeInterval) -> String? {
        guard autorepeat, let pressed else {
            pressed = (code, now)
            reported = false
            return nil
        }
        let sameKey = pressed.code == code
        guard !sameKey || (!reported && now - pressed.time < Self.shortestDelay) else { return nil }
        self.pressed = (code, now)
        reported = true
        return "key repeat: early sameKey=\(sameKey) interval=\(Int(((now - pressed.time) * 1000).rounded()))"
    }
}

private enum LayoutShapeBoundary: String {
    case space, punct, `return`, tab, none
    static func classify(_ item: LayoutReplayStroke, table: LayoutTable, language: LayoutLanguage) -> Self {
        switch item.stroke.code {
        case 49: return .space
        case 36, 76: return .return
        case 48: return .tab
        default:
            let text = item.text ?? table.string([item.stroke], in: language)
            return !text.isEmpty && text.unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.contains($0) || CharacterSet.symbols.contains($0) } ? .punct : .none
        }
    }
}

public extension LayoutCorrection {
    func plannedCounts(table: LayoutTable, target: LayoutLanguage) -> LayoutReplayCounts {
        var counts = LayoutReplayCounts()
        perform(table: table, target: target, select: { true }, send: {
            counts.posted(code: $0.stroke.code, text: $0.text)
            return true
        })
        return counts
    }
    func shapeMessage(kind: LayoutCorrectionKind, table: LayoutTable, target: LayoutLanguage, context: LayoutWordShapeContext) -> String {
        let counts = plannedCounts(table: table, target: target)
        let resultChars = (typoWord ?? word).dropLast(wordSuffix.count).reduce(0) { $0 + table.string([$1], in: target).count }
            + wordSuffix.reduce(0) { $0 + ($1.text?.count ?? 1) }
        let source = typoWord != nil && typoLanguage == nil ? target : target.other
        let boundaryClass = LayoutShapeBoundary.classify(boundary, table: table, language: source)
        let tailBoundaries = tail.filter { LayoutShapeBoundary.classify($0, table: table, language: source) != .none }.count
        let known = kind == .early || kind == .command || kind == .mixed ? context.startKnown : startKnown
        return "correction: shape kind=\(kind.rawValue) wordKeys=\(word.count) resultChars=\(resultChars) boundary=\(boundaryClass.rawValue) released=\(released) tailKeys=\(tail.count) tailBoundaries=\(tailBoundaries) startKnown=\(known) backspaces=\(context.backspaces) deletions=\(counts.deletions) characters=\(counts.characters)"
    }
}

public extension LayoutReplacement {
    func plannedCounts(table: LayoutTable) -> LayoutReplayCounts {
        var counts = LayoutReplayCounts()
        perform(table: table, select: { _ in true }, send: {
            counts.posted(code: $0.code, text: nil)
            return true
        }, sendText: {
            counts.posted(code: $0.code, text: $1)
            return true
        })
        return counts
    }
    func shapeMessage(table: LayoutTable) -> String {
        let counts = plannedCounts(table: table)
        return "toggle: shape branch=\(diagnosticBranch.rawValue) wordKeys=\(word.count) tailKeys=\(tail.count) trailingSpace=\(trailingSpace) deletions=\(counts.deletions) characters=\(counts.characters)"
    }
}

public enum LayoutEmptyWordReason: String, CaseIterable {
    case initial = "initial state"
    case enter = "return"
    case tab, click, arrow, command, control, option, function, escape, secure, overflow, backspace, boundary
    case appSwitch = "app switch"
    case layoutSwitch = "layout switch"
    case unknownLanguage = "unknown language"
    case activationAdmission = "activation admission"
    case activationRetained = "activation retained"
    case activationReplay = "activation replay"
    case eventQueueCancelled = "event queue cancelled"
    case invalidated, substitution, selection, correction, unsupported
    case nonLetter = "nonletter input"
    case contextLimit = "context limit"
    case replayBoundary = "replay boundary"
    case replayUnsupported = "replay unsupported"
    case replayOther = "replay other event"
    case retainedCopy = "retained copy failed"
    case refresh, recording, stopped
    case mainBusy = "main busy"
    case caseHotkey = "case hotkey"
    case noTable = "no table"
    case otherEvent = "other event"
    case pressAndHold = "press and hold popup"
    case replayRejected = "replay rejected"
    case historyMismatch = "history mismatch"
    case contextMismatch = "context mismatch"
    public static func reset(_ event: LayoutLogEvent?) -> Self {
        switch event {
        case .appSwitch, .correctionApp: return .appSwitch
        case .layoutSwitch, .correctionLayout: return .layoutSwitch
        case .click: return .click
        case .secureReset, .correctionSecure: return .secure
        default: return .invalidated
        }
    }
}

public enum LayoutUnknownLanguageDrops: String, CaseIterable {
    case none, one
    case few = "2-4"
    case many = "5+"
}

public struct LayoutBoundaryDiagnostic {
    public let event: LayoutLogEvent
    public let reason: LayoutEmptyWordReason
    public let unknownLanguageDrops: LayoutUnknownLanguageDrops
    public var message: String {
        guard event == .emptyWord else { return event.rawValue }
        return "\(event.rawValue) after \(reason.rawValue) unknown language drops=\(unknownLanguageDrops.rawValue)"
    }
}

public enum LayoutSourceOrigin: String {
    case tis
    case unicode
    case own
    case tisRead = "tis-read"
    case activationReplay = "activation-replay"
}

public struct LayoutSourceChangeDiagnostic {
    public let origin: LayoutSourceOrigin
    public let midWord: Bool
    public var message: String {
        "run reset: layout switch via \(origin.rawValue) \(midWord ? "mid-word" : "between-words")"
    }
}

public struct LayoutDiagnostics {
    private static let queue = DispatchQueue(label: "Homyak layout diagnostics", qos: .utility)
    private static let logger = Logger(subsystem: "local.pult", category: "layout")
    private var inactive: LayoutLogEvent?
    private var emptyReason: LayoutEmptyWordReason = .initial
    private var unknownLanguageDrops = 0
    public init() {}
    public static func ineligible(_ word: LayoutWordState) -> LayoutLogEvent {
        if word.blocked { return .blockedWord }
        return word.strokes.isEmpty ? .emptyWord : .ineligible
    }
    public func boundary(_ word: LayoutWordState, mixed: Bool = false) -> LayoutBoundaryDiagnostic {
        let drops: LayoutUnknownLanguageDrops = unknownLanguageDrops == 0 ? .none : unknownLanguageDrops == 1 ? .one : unknownLanguageDrops < 5 ? .few : .many
        return LayoutBoundaryDiagnostic(event: mixed ? .mixedLayout : Self.ineligible(word), reason: emptyReason, unknownLanguageDrops: drops)
    }
    public mutating func reset(_ reason: LayoutEmptyWordReason) { emptyReason = reason }
    public mutating func droppedUnknownLanguage(keyDown: Bool) {
        reset(.unknownLanguage)
        if keyDown { unknownLanguageDrops = min(5, unknownLanguageDrops + 1) }
    }
    public mutating func cancelledQueue(hadEvents: Bool, fallback: LayoutEmptyWordReason) {
        reset(hadEvents ? .eventQueueCancelled : fallback)
    }
    public mutating func keyDown(_ code: UInt16, flags: CGEventFlags, boundary: Bool, previousCount: Int, previouslyBlocked: Bool, word: LayoutWordState, overflowed: Bool) {
        if !word.strokes.isEmpty { unknownLanguageDrops = 0 }
        if flags.contains(.maskCommand) { emptyReason = .command }
        else if flags.contains(.maskControl) { emptyReason = .control }
        else if flags.contains(.maskAlternate) { emptyReason = .option }
        else if flags.contains(.maskSecondaryFn) { emptyReason = .function }
        else if code == 36 { emptyReason = .enter }
        else if code == 48 { emptyReason = .tab }
        else if code == 53 { emptyReason = .escape }
        else if [123, 124, 125, 126, 115, 119, 116, 121, 117].contains(code) { emptyReason = .arrow }
        else if overflowed || previousCount == 64 && word.blocked && !previouslyBlocked { emptyReason = .overflow }
        else if code == 51, previousCount > 0, word.strokes.isEmpty { emptyReason = .backspace }
        else if boundary || code == 49 {
            if previousCount > 0 || previouslyBlocked { emptyReason = .boundary }
        } else if word.strokes.isEmpty, !word.blocked, code != 51 { emptyReason = .unsupported }
    }
    public static func emitBoundary(_ diagnostic: LayoutBoundaryDiagnostic) {
        logger.notice("\(diagnostic.message, privacy: .public)")
    }
    public static func emitSourceChange(_ diagnostic: LayoutSourceChangeDiagnostic) {
        logger.notice("\(diagnostic.message, privacy: .public)")
    }
    public static func emitLearning(_ event: LayoutLearningEvent) {
        queue.async { logger.notice("\(event.rawValue, privacy: .public)") }
    }
    public static func emit(_ event: LayoutLogEvent) {
        queue.async { logger.notice("\(event.rawValue, privacy: .public)") }
    }
    public static func resetMessage(_ reason: LayoutEmptyWordReason) -> String { "run reset: \(reason.rawValue)" }
    public static func emitReset(_ reason: LayoutEmptyWordReason) { emitMessage(resetMessage(reason)) }
    public static func emitMessage(_ message: String) {
        queue.async { logger.notice("\(message, privacy: .public)") }
    }
    public static func emitBackspace(_ diagnostic: LayoutBackspaceDiagnostic) { emitMessage(diagnostic.message) }
    public static func emitOutcome(_ event: LayoutLogEvent, counts: LayoutReplayCounts, bundleID: String?) {
        emitMessage(outcomeMessage(event, counts: counts, bundleID: bundleID))
    }
    public static func outcomeMessage(_ event: LayoutLogEvent, counts: LayoutReplayCounts, bundleID: String?) -> String {
        "\(event.rawValue) deletions=\(counts.deletions) characters=\(counts.characters) bundle=\(bundleID ?? "unknown")"
    }
    public static func emitSlowTap(milliseconds: Int, type: CGEventType) {
        queue.async { logger.notice("\(slowTapMessage(milliseconds: milliseconds, type: type), privacy: .public)") }
    }
    public static func slowTapMessage(milliseconds: Int, type: CGEventType) -> String {
        let name: String
        switch type {
        case .keyDown: name = "keyDown"
        case .keyUp: name = "keyUp"
        case .flagsChanged: name = "flagsChanged"
        case .leftMouseDown: name = "leftMouseDown"
        case .rightMouseDown: name = "rightMouseDown"
        case .otherMouseDown: name = "otherMouseDown"
        case .leftMouseDragged: name = "leftMouseDragged"
        case .rightMouseDragged: name = "rightMouseDragged"
        case .otherMouseDragged: name = "otherMouseDragged"
        case .leftMouseUp: name = "leftMouseUp"
        case .rightMouseUp: name = "rightMouseUp"
        case .otherMouseUp: name = "otherMouseUp"
        case .scrollWheel: name = "scrollWheel"
        case .tapDisabledByTimeout: name = "tapDisabledByTimeout"
        case .tapDisabledByUserInput: name = "tapDisabledByUserInput"
        default: name = String(type.rawValue)
        }
        return "slow tap \(milliseconds) ms \(name)"
    }
    public mutating func updateInactive(_ reason: LayoutLogEvent?, report: (LayoutLogEvent) -> Void = Self.emit) {
        guard inactive != reason else { return }
        inactive = reason
        if let reason { report(reason) }
    }
}

public struct LayoutReplayCounts: Equatable {
    public private(set) var deletions = 0
    public private(set) var characters = 0
    public init() {}
    public mutating func posted(code: UInt16, text: String?) {
        if code == 51 { deletions += 1 }
        else { characters += text?.count ?? 1 }
    }
}

public struct LayoutBusyWatchdog {
    public private(set) var id = 0
    private var deadline: TimeInterval?
    public init() {}
    @discardableResult public mutating func begin(now: TimeInterval, continuing: Bool = false) -> Int {
        if continuing, deadline != nil { return id }
        id += 1
        deadline = now + 1
        return id
    }
    public mutating func expire(id: Int, now: TimeInterval) -> Bool {
        guard self.id == id, let deadline, now >= deadline else { return false }
        self.deadline = nil
        return true
    }
}

public enum LayoutReplayFailure: String, CaseIterable {
    case stale = "stale operation"
    case generation
    case app = "app changed"
    case layout = "layout mismatch"
    case select
    case send
    case secure
    public var toggleEvent: LayoutLogEvent {
        switch self {
        case .stale: return .toggleFailedStale
        case .generation: return .toggleFailedGeneration
        case .app: return .toggleFailedApp
        case .layout: return .toggleFailedLayout
        case .select: return .toggleFailedSelect
        case .send: return .toggleFailedSend
        case .secure: return .toggleFailedSecure
        }
    }
    public var correctionEvent: LayoutLogEvent {
        switch self {
        case .stale: return .correctionFailedStale
        case .generation: return .correctionFailedGeneration
        case .app: return .correctionFailedApp
        case .layout: return .correctionFailedLayout
        case .select: return .correctionFailedSelect
        case .send: return .correctionFailedSend
        case .secure: return .correctionFailedSecure
        }
    }
    public static func cancellation(_ reason: LayoutLogEvent) -> Self {
        switch reason {
        case .correctionApp: return .app
        case .correctionSecure: return .secure
        case .correctionLayout: return .layout
        default: return .stale
        }
    }
}

public final class LayoutTapLatency {
    public let now: () -> TimeInterval
    private let report: (Int, CGEventType) -> Void
    private var lastReport: TimeInterval?
    public init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, report: @escaping (Int, CGEventType) -> Void = LayoutDiagnostics.emitSlowTap) {
        self.now = now
        self.report = report
    }
    public func finish(type: CGEventType, started: TimeInterval) {
        let ended = now()
        let elapsed = ended - started
        guard elapsed > 0.020, lastReport.map({ ended - $0 >= 1 }) ?? true else { return }
        lastReport = ended
        report(Int(elapsed * 1000), type)
    }
}
