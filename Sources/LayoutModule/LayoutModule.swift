import AppKit
import ApplicationServices
import Carbon.HIToolbox
import HomyakCore
import BrathProtocol

public final class LayoutModule {
    public static let eventTag: Int64 = 0x50554C544C4159
    public static func markOwnEvent(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: eventTag)
    }
    public static func isOwnEvent(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.eventSourceUserData) == eventTag
    }
    public static func sendSpaceHoldEvent(_ event: CGEvent, pid: Int32, send: (CGEvent, LayoutEventRoute) -> Void = { event, route in
        switch route {
        case .application(let pid): event.postToPid(pid)
        case .session: event.post(tap: .cgSessionEventTap)
        }
    }) {
        send(event, LayoutEventRoute.route(event.type, pid: pid))
    }
    public var onStatusChange: (() -> Void)?
    private let hotkeys: HotkeyCenter
    private let settings: HomyakSettings
    private let lock = LayoutTapLock()
    private let tapInput: LayoutTapInput
    private let spaceHoldCenter: SpaceHoldCenter
    private let spaceHoldNow: () -> TimeInterval
    private let spaceHoldScheduler: LayoutSpaceHold.Scheduler?
    private lazy var spaceHold = LayoutSpaceHold(center: spaceHoldCenter, now: spaceHoldNow, schedule: spaceHoldScheduler, serialize: { [weak self] work in
        guard let self else { return }
        self.lock.lock(); defer { self.lock.unlock() }
        self.releaseKeyboardIfNeeded()
        work()
    }, secure: { IsSecureEventInputEnabled() }, pipeline: { [weak self] event in
        self?.receiveAfterSpace(event.type, event) != nil
    }, send: { event, pid in Self.sendSpaceHoldEvent(event, pid: pid) })
    private var inputContext = false
    private var table: LayoutTable?
    private var tap: CFMachPort?
    private var tapLoop: CFRunLoop?
    private var thread: Thread?
    private var retry: Timer?
    private var observers: [NSObjectProtocol] = []
    private var workspaceObserver: NSObjectProtocol?
    private var terminationObserver: NSObjectProtocol?
    private var sourceObservers: [NSObjectProtocol] = []
    private var state = LayoutTypingState()
    private lazy var learning = LayoutLearning(vocabulary: settings.layoutVocabulary, settle: { work in DispatchQueue.main.async(execute: work) })
    private var option = OptionGesture()
    private var eventQueue = LayoutEventQueue<CGEvent>()
    private var target: LayoutEventTarget { LayoutEventTarget(pid: LayoutFrontmost.currentPID, generation: generation) }
    private var pending: Bool { eventQueue.isPending }
    private var operation: Int { eventQueue.operation }
    private var generation = 0
    private var currentLanguage: LayoutLanguage?
    private var expectedSource: LayoutLanguage?
    private var currentPID: pid_t?
    private var appResume = LayoutAppResume()
    private var resumableStart: Bool { state.startKnownAtCursor && !busy && !retainedQueue.isPending }
    private var auto = true
    private var typoFix = false
    private var keepQuotes = true
    private var excludedIDs = Set<String>()
    private var recording = false
    private var dictionaries: [LayoutLanguage: String] = [:]
    private var failure: String?
    private var hotkeyOK = false
    private var caseHotkey = KeyCombo(keyCode: 6, carbonModifiers: UInt32(controlKey | optionKey))
    private var selection: LayoutSelection?
    private lazy var selectionPasteboard = SystemLayoutPasteboard()
    private var selectionGate = LayoutSelectionGate()
    private var selectionPending: Bool { selectionGate.pending }
    private let lexicon = LayoutLexicon()
    private lazy var dictionaryCache = LayoutDictionaryCache(lexicon: lexicon)
    private struct PendingCorrection {
        let id = UUID()
        let candidate: LayoutCandidate
        let token: Int
        let pid: pid_t?
        let bundleID = LayoutFrontmost.shared.bundleID
        var command = false
        var early = false
        var shapeContext = LayoutWordShapeContext(startKnown: false, backspaces: 0)
        var learningInput: LayoutTypingState.LearningInput?
        var applying = false
        var inserting = false
        var plan: LayoutCorrection
    }
    private var correction: PendingCorrection?
    private var busy: Bool { pending || selectionPending || correction != nil }
    private var diagnostics = LayoutDiagnostics()
    private var repeats = LayoutRepeatDiagnostic()
    private var pressAndHold = LayoutPressAndHold()
    private let pressAndHoldQueue = DispatchQueue(label: "local.pult.press-and-hold", qos: .userInitiated)
    private var watchdog = LayoutBusyWatchdog()
    private var decisionDeadline = LayoutDecisionDeadline()
    private let tapShutdown = LayoutTapShutdown()
    private var terminationReleased = false
    private var manualApplying = false
    private var stopped = false
    private var retainedQueue = LayoutRetainedQueue<CGEvent>()
    private var activationGate = LayoutActivationGate()
    private var sourceAfterActivationReplay = false
    public init(settings: HomyakSettings = .shared, hotkeys: HotkeyCenter = .shared, spaceHoldCenter: SpaceHoldCenter = .shared, spaceHoldNow: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, spaceHoldScheduler: LayoutSpaceHold.Scheduler? = nil) {
        self.settings = settings; self.hotkeys = hotkeys
        self.spaceHoldCenter = spaceHoldCenter
        self.spaceHoldNow = spaceHoldNow
        self.spaceHoldScheduler = spaceHoldScheduler
        tapInput = LayoutTapInput(lock: lock)
        lock.beforeLock = { if Thread.isMainThread { _ = LayoutTable.current() } }
        lock.stateIsActive = { [weak self] in self?.hasMouseState ?? false }
    }
    private var hasMouseState: Bool {
        spaceHold.hasPendingSpace || inputContext || state.watchesMouse || busy || selection != nil || manualApplying || retainedQueue.isPending || activationGate.waiting
    }
    public var status: String? {
        lock.lock(); defer { lock.unlock() }
        if let failure { return failure }
        if !hotkeyOK { return "Раскладка: сочетание регистра занято" }
        for language in LayoutLanguage.allCases where dictionaries[language] == nil { return "Нет словаря \(language.dictionary)" }
        return nil
    }
    public func start() {
        guard settings.layoutEnabled, !stopped else { return }
        spaceHold.setAvailable(false)
        settings.layoutVocabulary.importSeed()
        do { table = try LayoutTable.enabled() } catch { failure = error.localizedDescription; diagnostics.updateInactive(.noTable); return }
        _ = LayoutTable.current()
        LayoutFrontmost.shared.update()
        let available = NSSpellChecker.shared.availableLanguages
        for language in LayoutLanguage.allCases {
            dictionaries[language] = available.first { $0 == language.dictionary } ?? available.first { $0.hasPrefix(language.dictionary + "_") || $0.hasPrefix(language.dictionary + "-") }
        }
        refresh()
        refreshHotkey()
        observers.append(NotificationCenter.default.addObserver(forName: .homyakSettingsDidChange, object: settings, queue: .main) { [weak self] notification in
            if notification.userInfo?["key"] as? String == "layoutVocabulary" { return }
            self?.refresh()
            if notification.userInfo?["key"] as? String == "layoutCaseHotkey" { self?.refreshHotkey() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: .homyakHotkeyRecordingChanged, object: nil, queue: .main) { [weak self] notification in
            guard let self else { return }
            self.lock.lock()
            self.recording = notification.userInfo?["recording"] as? Bool ?? false
            self.invalidate(resetReason: .recording)
            self.updateInactive()
            self.lock.unlock()
            if self.recording { self.hotkeys.unregister(id: "layout.case") } else { self.refreshHotkey() }
        })
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            LayoutFrontmost.shared.update(activated: true)
            self?.refreshSource()
            self?.refresh()
        }
        terminationObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] notification in
            guard let self, let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self.lock.lock(); defer { self.lock.unlock() }
            self.appResume.forget(app.processIdentifier)
        }
        for name in [kTISNotifySelectedKeyboardInputSourceChanged as String, kTISNotifyEnabledKeyboardInputSourcesChanged as String] {
            sourceObservers.append(DistributedNotificationCenter.default().addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in self?.refreshSource() })
        }
        observers.append(NotificationCenter.default.addObserver(forName: NSTextInputContext.keyboardSelectionDidChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.refreshSource() })
        createTap()
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.createTap() }
        retry = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    public func beginTermination() { tapShutdown.begin() }
    public func cancelTermination() {
        tapShutdown.cancel { [weak self] in self?.terminationReleased = false }
    }
    public func stop() {
        beginTermination()
        lock.lock(); stopped = true; lock.unlock()
        tapShutdown.finish()
        lock.lock()
        spaceHold.setAvailable(false)
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        lock.unlock()
        retry?.invalidate()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        if let workspaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver) }
        if let terminationObserver { NSWorkspace.shared.notificationCenter.removeObserver(terminationObserver) }
        for observer in sourceObservers { DistributedNotificationCenter.default().removeObserver(observer) }
        sourceObservers.removeAll()
        hotkeys.unregister(id: "layout.case")
        settings.layoutVocabulary.flush()
    }
    private func refresh() {
        lock.lock(); defer { lock.unlock() }
        guard !stopped else { return }
        auto = settings.layoutAutoSwitch
        typoFix = settings.layoutTypoFix
        keepQuotes = settings.layoutKeepQuotes
        excludedIDs = Set(settings.layoutExcludedBundleIDs)
        retainedQueue.validate(recipient: LayoutFrontmost.shared.activation)
        invalidate(reason: currentPID != LayoutFrontmost.shared.pid ? .appSwitch : nil, resetReason: currentPID != LayoutFrontmost.shared.pid ? .appSwitch : .refresh)
        currentPID = LayoutFrontmost.shared.pid
        updateInactive()
    }
    private func refreshSource() {
        let language = LayoutTable.sourceChanged()
        let refreshedTable = try? LayoutTable.enabled()
        lock.lock(); defer { lock.unlock() }
        let changedTable = table?.sourceIDs != refreshedTable?.sourceIDs
        table = refreshedTable
        if expectedSource != nil && language == expectedSource && !changedTable { expectedSource = nil; currentLanguage = language }
        else {
            let awaitingOwnSource = expectedSource != nil
            expectedSource = nil
            if awaitingOwnSource || language != currentLanguage || changedTable { invalidate(reason: .layoutSwitch, sourceOrigin: .tis); currentLanguage = language }
        }
        updateInactive()
    }
    public func retryHotkey() { if !hotkeyOK && !recording { refreshHotkey() } }
    public func refreshHotkey() {
        guard settings.layoutEnabled, !stopped, !recording else { return }
        let combo = settings.layoutCaseHotkey
        lock.lock(); caseHotkey = combo; lock.unlock()
        hotkeyOK = hotkeys.register(id: "layout.case", combo: combo) { [weak self] in
            guard let self else { return }
            self.lock.lock(); defer { self.lock.unlock() }
            guard !self.busy, !self.recording, !IsSecureEventInputEnabled(), LayoutCurrentSource.shared.value != nil else { return }
            self.changeCase()
        }
        onStatusChange?()
    }
    private func updateInactive() {
        let reason: LayoutLogEvent?
        if recording { reason = .recording }
        else if IsSecureEventInputEnabled() { reason = .secure }
        else if LayoutCurrentSource.shared.value == nil { reason = .unknownLayout }
        else if table == nil { reason = .noTable }
        else if dictionaries.count != 2 { reason = .noDictionaries }
        else { reason = nil }
        diagnostics.updateInactive(reason)
    }
    private func invalidate(reason: LayoutLogEvent? = nil, sourceOrigin: LayoutSourceOrigin? = nil, resetReason: LayoutEmptyWordReason? = nil) {
        let leaving = reason == .appSwitch && resumableStart
        if let reason, reason != .layoutSwitch { LayoutDiagnostics.emit(reason) }
        cancelPending(reason: reason == .appSwitch ? .correctionApp : reason == .layoutSwitch ? .correctionLayout : nil, resetReason: resetReason ?? .reset(reason), sourceOrigin: sourceOrigin)
        guard reason == .appSwitch else { return }
        let resume = appResume.switched(from: currentPID, to: LayoutFrontmost.shared.pid, startKnown: leaving, now: ProcessInfo.processInfo.systemUptime)
        guard resume, !retainedQueue.isPending, !IsSecureEventInputEnabled() else { return }
        state.resumeAtWordStart()
        LayoutDiagnostics.emit(.resumeAfterCommandTab)
    }
    private func armWatchdog() {
        let previous = watchdog.id
        let id = watchdog.begin(now: ProcessInfo.processInfo.systemUptime, continuing: busy)
        guard id != previous else { return }
        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.expireBusy(id: id)
        }
    }
    private func expireBusy(id: Int) {
        lock.lock(); defer { lock.unlock() }
        guard busy, watchdog.expire(id: id, now: ProcessInfo.processInfo.systemUptime) else { return }
        if correction != nil { LayoutDiagnostics.emit(.correctionWatchdog) }
        if selectionPending { LayoutDiagnostics.emit(.selectionWatchdog) }
        let original = target
        let preserveState = !manualApplying && correction?.applying != true && eventQueue.count == 0
        let previousState = state
        let previousDiagnostics = diagnostics
        cancelPending(reason: .correctionStale)
        if preserveState, target.pid == original.pid, LayoutCurrentSource.shared.value == currentLanguage,
           !stopped, !recording, !IsSecureEventInputEnabled() { state = previousState; diagnostics = previousDiagnostics }
        LayoutDiagnostics.emit(.watchdog)
    }

    private func createTap() {
        let permitted = AXIsProcessTrusted() && CGPreflightListenEventAccess()
        lock.lock(); defer { lock.unlock() }
        guard !stopped else { return }
        if let tap {
            if !permitted || !CGEvent.tapIsEnabled(tap: tap) { recoverTap(tap) }
            return
        }
        guard thread == nil else { return }
        guard permitted else {
            spaceHold.setAvailable(false)
            LayoutDiagnostics.emit(.tapPermission)
            failure = "Раскладка: нужны Универсальный доступ и Мониторинг ввода"; onStatusChange?(); return
        }
        let thread = Thread { [weak self] in
            guard let self else { return }
            let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged] + LayoutMouseGesture.types
            let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
            let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                return Unmanaged<LayoutModule>.fromOpaque(context).takeUnretainedValue().receive(type, event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque())
            self.lock.lock()
            LayoutDiagnostics.emit(port == nil ? .tapCreation : .tapCreated)
            self.tap = port
            if port == nil { self.spaceHold.setAvailable(false) }
            self.failure = port == nil ? "Раскладка: перехватчик не создан" : nil
            self.tapLoop = CFRunLoopGetCurrent()
            self.tapShutdown.connect(loop: CFRunLoopGetCurrent()) { [weak self] in self?.serviceKeyboardSafety() }
            let stopped = self.stopped
            self.lock.unlock()
            DispatchQueue.main.async { [weak self] in self?.onStatusChange?() }
            if let port, !stopped, let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) {
                CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
                self.lock.lock()
                let enabled = !self.stopped && self.recoverTap(port)
                self.lock.unlock()
                if enabled { CFRunLoopRun() }
                CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .commonModes)
                CFMachPortInvalidate(port)
            } else if let port {
                LayoutDiagnostics.emit(.tapSource)
                self.lock.lock(); self.retireTap(port); self.lock.unlock()
            }
            if self.tapShutdown.isRequested { self.serviceKeyboardSafety() }
            self.tapShutdown.disconnect()
            self.lock.lock(); self.spaceHold.setAvailable(false); self.tap = nil; self.tapLoop = nil; self.thread = nil; self.lock.unlock()
        }
        self.thread = thread
        thread.name = "Homyak layout events"
        thread.start()
    }
    private func receive(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if tapShutdown.isRequested, !terminationReleased { serviceKeyboardSafety() }
        return tapInput.receive(type: type, passthrough: Unmanaged.passUnretained(event), bypass: tapShutdown.isRequested) {
            receiveLocked(type, event)
        }
    }
    private func serviceKeyboardSafety() {
        if terminationReleased { return }
        lock.lock(); defer { lock.unlock() }
        releaseKeyboardIfNeeded()
        if let remaining = decisionDeadline.remaining, remaining > 0 { tapShutdown.wake(after: remaining) }
    }
    private func releaseKeyboardIfNeeded() {
        let expired = decisionDeadline.expired
        guard tapShutdown.isRequested || expired else { return }
        if expired, decisionDeadline.shouldLogRelease() { LayoutDiagnostics.emit(.correctionMainBusy) }
        decisionDeadline.cancel()
        learning.cancel()
        generation += 1
        correction = nil
        selection = nil
        selectionGate.finish()
        manualApplying = false
        let resetReason: LayoutEmptyWordReason = tapShutdown.isRequested ? .stopped : .mainBusy
        state.reset(reason: resetReason)
        diagnostics.reset(resetReason)
        option.reset(clearHeldKeys: true)
        inputContext = false
        LayoutEmergencyRelease.drain(queue: &eventQueue, retained: &retainedQueue, secure: { IsSecureEventInputEnabled() }) { event, pid in
            Self.markOwnEvent(event)
            event.postToPid(pid)
        }
        if tapShutdown.isRequested { spaceHold.setAvailable(false); terminationReleased = true }
    }
    private func receiveLocked(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        releaseKeyboardIfNeeded()
        if tapShutdown.isRequested { return Unmanaged.passUnretained(event) }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            option.reset(clearHeldKeys: true)
            LayoutDiagnostics.emit(type == .tapDisabledByTimeout ? .tapTimeout : .tapUser)
            if pending { cancelPending() }
            invalidate(resetReason: .unsupported)
            spaceHold.setAvailable(false)
            if let tap, !stopped { recoverTap(tap) }
            return Unmanaged.passUnretained(event)
        }
        if Self.isOwnEvent(event) { return Unmanaged.passUnretained(event) }
        if type == .flagsChanged, event.flags.contains(.maskAlternate) {
            option.reconcileHeldKeys { CGEventSource.keyState(.hidSystemState, key: $0) }
        }
        option.observe(type, code: UInt16(event.getIntegerValueField(.keyboardEventKeycode)))
        let mouseReset = LayoutMouseGesture.cancelsPending(type) && hasMouseState
        let before = generation
        defer { if mouseReset, generation != before { LayoutDiagnostics.emit(.click) } }
        updateInactive()
        if IsSecureEventInputEnabled() {
            spaceHold.reset()
            option.reset(clearHeldKeys: true)
            retainedQueue.cancel()
            if !state.strokes.isEmpty || busy { LayoutDiagnostics.emit(.secureReset) }
            if pending { cancelPending() }
            invalidate(resetReason: .secure)
            diagnostics.reset(.secure)
            return Unmanaged.passUnretained(event)
        }
        noteResumeInput(type, event)
        noteRepeat(type, event)
        if type == .keyDown { pressAndHold.keyDown() }
        if spaceHold.receive(type, event, pid: LayoutFrontmost.shared.activation.retainedRecipient(for: event).pid) { return nil }
        return receiveAfterSpace(type, event)
    }
    private func noteRepeat(_ type: CGEventType, _ event: CGEvent) {
        guard type == .keyDown else { return }
        let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let autorepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if let message = repeats.keyDown(code: code, autorepeat: autorepeat, now: ProcessInfo.processInfo.systemUptime) {
            LayoutDiagnostics.emitMessage(message)
        }
    }
    private func noteResumeInput(_ type: CGEventType, _ event: CGEvent) {
        switch type {
        case .keyDown:
            let modifiers = event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskSecondaryFn])
            if event.getIntegerValueField(.keyboardEventKeycode) == 48, modifiers == .maskCommand {
                appResume.commandTab(from: currentPID, startKnown: resumableStart)
            } else { appResume.typed() }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            appResume.click(in: currentPID, startKnown: resumableStart, now: ProcessInfo.processInfo.systemUptime)
        default:
            break
        }
    }
    private func receiveAfterSpace(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let allowOptionTap = !busy && !retainedQueue.isPending
        guard admitActivation(event) else { return Unmanaged.passUnretained(event) }
        if retainForReplay(event) { return nil }
        guard !stopped else { return Unmanaged.passUnretained(event) }
        let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let admissionGeneration = generation
        let admission = LayoutInputAdmission.action(type: type, code: code, flags: event.flags, busy: busy, selection: selectionPending, correction: correction != nil, applying: manualApplying || correction?.applying == true)
        if admission == .passRelease { option.cancel(); return Unmanaged.passUnretained(event) }
        if admission == .cancelOperation {
            if [58, 61].contains(code), type == .flagsChanged { LayoutDiagnostics.emit(.busy) }
            cancelPending()
        }
        if admission == .cancelSelection, selectionGate.cancel(generation: generation) {
            LayoutDiagnostics.emit(.selectionContext)
            generation += 1
            state.reset(reason: .selection)
            diagnostics.reset(.selection)
            option.reset()
        }
        if let reason = correctionCancellation() { cancelPending(reason: reason) }
        if pending && (eventQueue.target != target || LayoutCurrentSource.shared.value != currentLanguage) {
            invalidate(reason: eventQueue.target != target ? .appSwitch : .layoutSwitch)
        }
        guard admitActivation(event, interrupted: generation != admissionGeneration) else { return Unmanaged.passUnretained(event) }
        if retainForReplay(event) { return nil }
        if pending {
            if LayoutMouseGesture.cancelsPending(type) || eventQueue.count >= eventQueue.limit {
                cancelPending(resetReason: LayoutMouseGesture.cancelsPending(type) ? .click : .overflow)
                guard admitActivation(event, interrupted: true) else { return Unmanaged.passUnretained(event) }
                return retainForReplay(event) ? nil : Unmanaged.passUnretained(event)
            }
            if let copy = event.copy(), eventQueue.append(copy) { return nil }
            diagnostics.reset(.eventQueueCancelled)
        }
        return handle(type, event, allowOptionTap: allowOptionTap) ? Unmanaged.passUnretained(event) : nil
    }
    private func handle(_ type: CGEventType, _ event: CGEvent, literal: String? = nil, allowOptionTap: Bool = true) -> Bool {
        if LayoutMouseGesture.preservesTyping(type) { return true }
        guard !recording else { invalidate(resetReason: .recording); return true }
        guard !IsSecureEventInputEnabled() else { invalidate(resetReason: .secure); diagnostics.reset(.secure); return true }
        guard let table else { invalidate(resetReason: .noTable); return true }
        guard type == .keyDown || type == .keyUp || type == .flagsChanged else { invalidate(resetReason: LayoutMouseGesture.cancelsPending(type) ? .click : .otherEvent); return true }
        if type == .flagsChanged, event.flags.contains(.maskSecondaryFn) {
            state.modifiersChanged(event.flags)
            diagnostics.reset(.function)
            learning.cancel()
            if correction != nil { LayoutDiagnostics.emit(.correctionInput); reportCorrection(.correctionFailedStale) }
            correction = nil
        }
        let observed = LayoutCurrentSource.shared.observeTyping(event, table: table)
        let sourceOrigin: LayoutSourceOrigin = sourceAfterActivationReplay && [.tis, .tisRead].contains(observed.origin) ? .activationReplay : observed.origin
        sourceAfterActivationReplay = false
        let pid = LayoutFrontmost.currentPID
        guard let language = observed.language else {
            if currentPID != pid { invalidate(reason: .appSwitch) }
            else if currentLanguage != nil { invalidate(reason: .layoutSwitch, sourceOrigin: sourceOrigin) }
            currentLanguage = nil; currentPID = pid; expectedSource = nil
            if type == .keyDown, state.replayedKeyDown(UInt16(event.getIntegerValueField(.keyboardEventKeycode)), flags: event.flags, table: table, language: .english, literal: literal ?? retainedLiteral(event, table: table, ownOnly: false), keepQuotes: keepQuotes) {
                LayoutDiagnostics.emit(.mixedLayout)
            }
            diagnostics.droppedUnknownLanguage(keyDown: type == .keyDown)
            return true
        }
        let literal = literal ?? retainedLiteral(event, table: table)
        if currentLanguage != language || currentPID != pid {
            expectedSource = nil
            invalidate(reason: currentPID != pid ? .appSwitch : .layoutSwitch, sourceOrigin: sourceOrigin)
            currentLanguage = language; currentPID = pid
        }
        let flags = event.flags
        if type == .keyDown || type == .flagsChanged { inputContext = true }
        if type == .flagsChanged {
            let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            if option.flags(flags, keyCode: code, eligible: allowOptionTap) {
                LayoutDiagnostics.emit(.optionTap)
                manual(language: language)
            } else if [58, 61].contains(code), !flags.contains(.maskAlternate) {
                LayoutDiagnostics.emit(option.rejection ?? .notSingle)
            }
            return true
        }
        if type == .keyUp { return true }
        option.cancel()
        guard type == .keyDown else { invalidate(); return true }
        if correction?.inserting == true, correction?.applying != true {
            LayoutDiagnostics.emit(.correctionInput)
            correction = nil
        }
        let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        if hotkeyOK, LayoutCaseShortcut.matches(code: code, flags: flags, combo: caseHotkey) { return true }
        let stroke = LayoutStroke(code, flags: flags).preservingQuote(table: table, language: language, enabled: keepQuotes, literal: literal)
        if flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskSecondaryFn]).isEmpty, state.maySubstitute(stroke) {
            learning.cancel()
            LayoutDiagnostics.emit(.substitution)
            if correction != nil { LayoutDiagnostics.emit(.correctionSubstitution); reportCorrection(.correctionFailedStale); correction = nil }
            state.reset(reason: .substitution)
            diagnostics.reset(.substitution)
            return true
        }
        let settledWord = learning.continued(by: stroke, table: table, flags: flags)
        if correction?.plan.released == true {
            if !flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskSecondaryFn]).isEmpty || (code != 51 && !table.isText(stroke)) {
                LayoutDiagnostics.emit(.correctionInput)
                reportCorrection(.correctionFailedStale)
                correction = nil
            } else {
                correction?.plan.append(LayoutReplayStroke(stroke, text: table.isBoundary(stroke) || stroke.keepsQuote ? (literal ?? table.string([stroke], in: language)) : nil))
                if correction?.plan.cancelled == true { LayoutDiagnostics.emit(.correctionBoundary); reportCorrection(.correctionFailedStale); correction = nil }
            }
        }
        if flags.contains(.maskCommand) { LayoutDiagnostics.emit(.command) }
        else if flags.contains(.maskControl) { LayoutDiagnostics.emit(.control) }
        else if [36, 76].contains(code) { LayoutDiagnostics.emit(.enter) }
        else if code == 48 { LayoutDiagnostics.emit(.tab) }
        else if code == 53 { LayoutDiagnostics.emit(.escape) }
        else if [123, 124, 125, 126, 115, 119, 116, 121, 117].contains(code) { LayoutDiagnostics.emit(.arrow) }
        let overflowed = state.overflowed
        let learningInput = state.learningInput(current: language, table: table)
        let mixed = (table.isBoundary(stroke) || [49, 36, 76, 48].contains(code)) && flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskSecondaryFn]).isEmpty ? state.mixedWord(current: language, table: table) : nil
        let command = state.commandPrefix(code, flags: flags, table: table, language: language, auto: auto, excluded: excludedIDs.contains(LayoutFrontmost.shared.bundleID ?? ""), secure: false)
        let ineligible = diagnostics.boundary(state.word, mixed: state.mixedLayout)
        let wordDiagnosticReported = state.wordDiagnosticReported
        let previousCount = state.word.strokes.count
        let previouslyBlocked = state.word.blocked
        let earlyWord = state.earlyPrefix != nil
        let shapeContext = state.wordShapeContext
        let word = state.keyDown(event, table: table, language: language, literal: literal, keepQuotes: keepQuotes)
        if word == nil, code != 51, table.isLetter(stroke), !state.word.blocked { watchPressAndHold() }
        diagnostics.keyDown(code, flags: flags, boundary: table.isBoundary(stroke), previousCount: previousCount, previouslyBlocked: previouslyBlocked, word: state.word, overflowed: !overflowed && state.overflowed)
        if let word = command ?? word, correction == nil {
            if earlyWord { return true }
            if word.isEmpty, mixed == nil, wordDiagnosticReported { learning.cancel(); return true }
            if ineligible.event == .mixedLayout, mixed == nil {
                learning.cancel()
                boundarySkipped(ineligible)
                return true
            }
            let completedInput = learningInput?.ending(with: stroke, language: language, table: table)
            if !settledWord, command == nil, !excludedIDs.contains(LayoutFrontmost.shared.bundleID ?? ""), let learningInput = completedInput {
                learning.typed(learningInput.word, language: language, tokenLength: learningInput.tokenLength, separated: learningInput.separated)
            }
            guard auto || typoFix else { boundarySkipped(.autoOff); return true }
            guard !excludedIDs.contains(LayoutFrontmost.shared.bundleID ?? "") else { boundarySkipped(.excluded); return true }
            let commandCandidate = command.map { _ in LayoutCandidate(original: table.string([stroke], in: language), alternate: table.string([stroke], in: language.other), language: language) }
            let typedWord = table.string(LayoutDecision.wordStrokes(word, table: table), in: language)
            let rule = LayoutDecision.rule(for: mixed?.candidate.original ?? commandCandidate?.original ?? typedWord, command: command != nil, vocabulary: settings.layoutVocabulary)
            let typoCandidate = mixed == nil && command == nil ? LayoutTypoFix.candidate(word, current: language, table: table, enabled: typoFix, rule: rule) : nil
            guard let candidate = mixed?.candidate ?? commandCandidate ?? LayoutDecision.candidate(word, current: language, table: table, rule: rule) ?? LayoutDecision.punctuatedCandidate(word, current: language, table: table) ?? typoCandidate else { boundarySkipped(ineligible); return true }
            if rule == .keep { return true }
            guard (auto && (mixed != nil ? dictionaries[language] != nil : (command != nil || rule == .convert || dictionaries.count == 2))) || (typoCandidate != nil && dictionaries[.russian] != nil) else { boundarySkipped(.noDictionaries); return true }
            if let trigger = event.copy() {
                let boundary = LayoutReplayStroke(stroke, text: command != nil ? table.string([stroke], in: language.other) : (table.isBoundary(stroke) ? (literal ?? table.string([stroke], in: language)) : nil))
                let job = PendingCorrection(candidate: candidate, token: generation, pid: LayoutFrontmost.shared.pid, command: command != nil, shapeContext: shapeContext, learningInput: completedInput?.matching(candidate), plan: mixed?.correction(boundary: boundary, now: ProcessInfo.processInfo.systemUptime) ?? state.correction(word: word, boundary: boundary, now: ProcessInfo.processInfo.systemUptime))
                armWatchdog()
                correction = job
                decisionDeadline.begin(id: job.id)
                tapShutdown.wake(after: LayoutDecisionDeadline.interval)
                let operation = eventQueue.begin(target: target, trigger: trigger)
                DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 0.04) { [weak self] in self?.releaseCorrection(id: job.id, operation: operation) }
                DispatchQueue.main.async { [weak self] in self?.decide(id: job.id) }
                return false
            }
            learning.cancel()
            reportCorrection(.correctionFailedSend)
        }
        if word == nil, correction == nil, !pending, state.earlyPrefix == nil, !state.word.blocked, !state.mixedLayout, !state.overflowed,
           let candidate = LayoutEarlySwitch.candidate(state.earlyWord, current: language, table: table, vocabulary: settings.layoutVocabulary, auto: auto, excluded: excludedIDs.contains(LayoutFrontmost.shared.bundleID ?? "")),
           let trigger = event.copy() {
            let prefix = state.word.strokes
            let job = PendingCorrection(candidate: candidate, token: generation, pid: LayoutFrontmost.shared.pid, early: true, shapeContext: state.wordShapeContext, plan: LayoutCorrection(word: Array(prefix.dropLast()), boundary: LayoutReplayStroke(stroke), now: ProcessInfo.processInfo.systemUptime))
            armWatchdog()
            correction = job
            decisionDeadline.begin(id: job.id)
            tapShutdown.wake(after: LayoutDecisionDeadline.interval)
            let operation = eventQueue.begin(target: target, trigger: trigger)
            DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 0.04) { [weak self] in self?.releaseCorrection(id: job.id, operation: operation) }
            DispatchQueue.main.async { [weak self] in self?.decide(id: job.id) }
            return false
        }
        return true
    }
    private func watchPressAndHold() {
        let key = pressAndHold.key
        for delay in LayoutPressAndHold.delays {
            pressAndHoldQueue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.checkPressAndHold(key) }
        }
    }
    private func checkPressAndHold(_ key: Int) {
        lock.lock()
        let last = !stopped && pressAndHold.isLast(key)
        lock.unlock()
        guard last, LayoutPressAndHold.visible() else { return }
        lock.lock(); defer { lock.unlock() }
        guard !stopped, !pending, correction == nil else { return }
        pressAndHoldAppeared()
    }
    @discardableResult private func pressAndHoldAppeared() -> Bool {
        guard !selectionPending, !manualApplying, correction?.applying != true else { return false }
        pressAndHold.reported()
        let wordClosed = correction.map { !$0.early } ?? false
        LayoutPressAndHold.apply(wordClosed: wordClosed, update: { $0(&state) }, cancel: {
            if pending || correction != nil { cancelPending(reason: .correctionInput, resetReason: .pressAndHold) }
            else { learning.cancel(); state.reset(reason: .pressAndHold) }
        })
        diagnostics.reset(.pressAndHold)
        return true
    }
    private func boundarySkipped(_ event: LayoutLogEvent) {
        LayoutDiagnostics.emit(event)
    }
    private func boundarySkipped(_ diagnostic: LayoutBoundaryDiagnostic) {
        LayoutDiagnostics.emitBoundary(diagnostic)
    }
    private func releaseCorrection(id: UUID, operation: Int) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.releaseCorrection(id: id, operation: operation) }
            return
        }
        lock.lock(); defer { lock.unlock() }
        guard !tapShutdown.isRequested, !decisionDeadline.expired else { tapShutdown.wake(); return }
        guard var job = correction, job.id == id, !job.applying else { return }
        guard job.token == generation, pending, operation == self.operation else { cancelPending(reason: .correctionStale); return }
        if let reason = correctionCancellation() { cancelPending(reason: reason); return }
        guard job.plan.release(now: ProcessInfo.processInfo.systemUptime) else { return }
        if job.early { correction = nil; finishPending(); return }
        LayoutDiagnostics.emit(.released)
        if job.plan.cancelled { LayoutDiagnostics.emit(.correctionBoundary); reportCorrection(.correctionFailedStale) }
        correction = job.plan.cancelled ? nil : job
        let recipient = eventQueue.target
        if let trigger = takeQueuedTrigger(operation: operation, current: target), recipient == target, !postHeld(trigger, pid: recipient?.pid) { return }
        finishPending()
    }
    private func prepareInsertion(id: UUID) -> TimeInterval? {
        lock.lock(); defer { lock.unlock() }
        guard var job = correction, job.id == id, job.token == generation,
              !job.applying, !job.early, !job.command, job.candidate.language == .russian,
              job.plan.permitsInsertion, correctionCancellation() == nil else { return nil }
        job.inserting = true
        if !job.plan.released {
            guard job.plan.release(now: max(ProcessInfo.processInfo.systemUptime, job.plan.deadline)) else { return nil }
        }
        correction = job
        // Release the boundary and any queued input before the synchronous dictionary pass.
        // Replaying a queued keyDown cancels this job through the inserting flag.
        if pending {
            let recipient = eventQueue.target
            if let trigger = takeQueuedTrigger(operation: operation, current: target), recipient == target, !postHeld(trigger, pid: recipient?.pid) { return nil }
            finishPending()
        }
        guard !pending, correction?.id == id, correction?.plan.permitsInsertion == true else { return nil }
        return ProcessInfo.processInfo.systemUptime + LayoutTypoFix.insertionInterval
    }
    private func decide(id: UUID) {
        let popup = LayoutPressAndHold.visible(within: LayoutPressAndHold.decisionLimit, on: pressAndHoldQueue)
        lock.lock()
        guard let job = correction, job.id == id, let decisionTable = table else { reportCorrection(.correctionFailedStale); lock.unlock(); return }
        guard !tapShutdown.isRequested, decisionDeadline.start(id: id, keepDeadline: job.early) else {
            tapShutdown.wake()
            lock.unlock()
            return
        }
        if popup, pressAndHoldAppeared() {
            lock.unlock()
            return
        }
        let previousContext = state.previousWordContext(before: job.plan)
        lock.unlock()
        var answers: [LayoutLanguage: Bool] = [:]
        let rule = LayoutDecision.rule(for: job.candidate.original, command: job.command, vocabulary: settings.layoutVocabulary)
        let decision: LayoutDecision.Result
        if job.early {
            let prefix = job.candidate.original.lowercased()
            let completions = dictionaries[job.candidate.language].flatMap { dictionary in
                NSSpellChecker.shared.completions(forPartialWordRange: NSRange(location: 0, length: prefix.utf16.count), in: prefix, language: dictionary, inSpellDocumentWithTag: 0)
            }
            let allowed = LayoutEarlySwitch.permits(job.candidate, veto: LayoutEarlySwitch.veto(completions))
            decision = .init(allowed ? .letters : nil)
        } else if job.candidate.mixed {
            let allowed = job.candidate.mixedConversion(auto: auto, excluded: excludedIDs.contains(LayoutFrontmost.shared.bundleID ?? ""), secure: IsSecureEventInputEnabled(), rule: rule, vocabulary: settings.layoutVocabulary) { [self] text, language in
                let known = dictionaryKnown(text, language: language)
                answers[language] = known
                return known
            }
            decision = .init(allowed ? .knownWord : nil)
        } else if auto && (dictionaries.count == 2 || rule == .convert || job.command) {
            decision = job.command ? .init(rule == .keep ? nil : .knownWord) : LayoutDecision.conversion(job.plan.word, current: job.candidate.language, table: decisionTable, rule: rule, vocabulary: settings.layoutVocabulary, previousContext: previousContext, typoFix: typoFix && job.plan.startKnown, lexicon: lexicon, deadline: job.plan.deadline) { [self] text, language in
                let known = dictionaryKnown(text, language: language) ?? false
                answers[language] = known
                return known
            }
        } else { decision = .init() }
        let typo = !job.early && !job.command && !job.candidate.mixed ? LayoutTypoFix.replacement(job.plan.word, current: job.candidate.language, table: decisionTable, enabled: typoFix && job.plan.startKnown, layoutConverted: decision.reason != nil, prepareInsertion: { [self] in prepareInsertion(id: job.id) }, backspaces: job.shapeContext.backspaces, rule: rule, lexicon: lexicon, deadline: job.plan.deadline, now: { [self] in
            lock.lock(); defer { lock.unlock() }
            return correction?.id == job.id ? ProcessInfo.processInfo.systemUptime : .infinity
        }) { [self] text, language in
            dictionaryKnown(text, language: language)
        } : (strokes: Optional<[LayoutStroke]>.none, rejection: Optional<LayoutLogEvent>.none)
        lock.lock(); defer { lock.unlock() }
        if job.early { releaseKeyboardIfNeeded() }
        guard var active = correction, active.id == id else { reportCorrection(.correctionFailedStale); return }
        if active.early, !decisionDeadline.start(id: id) { tapShutdown.wake(); return }
        if let reason = correctionCancellation() { cancelPending(reason: reason); return }
        let reason = decision.apply(to: &active.plan, now: ProcessInfo.processInfo.systemUptime)
        if decision.typo == nil, let fixed = typo.strokes, ProcessInfo.processInfo.systemUptime < active.plan.deadline || active.inserting {
            active.plan.fixTypo(with: fixed)
        }
        let isTypo = active.plan.typoWord != nil
        let outputLanguage = active.plan.target(from: active.candidate.language)
        let changesLayout = !isTypo || outputLanguage != active.candidate.sourceLanguage
        if !decision.suffix.isEmpty { active.learningInput = nil }
        correction = active
        let earlyAllowed = !active.early || LayoutEarlySwitch.candidate(state.earlyWord, current: active.candidate.language, table: decisionTable, vocabulary: settings.layoutVocabulary, auto: auto, excluded: excludedIDs.contains(LayoutFrontmost.shared.bundleID ?? ""), secure: IsSecureEventInputEnabled()) != nil
        if (reason == nil && !isTypo) || !earlyAllowed {
            if !active.early {
                if let rejection = typo.rejection ?? decision.rejection { LayoutDiagnostics.emit(rejection) }
                else if answers[active.candidate.language] == true { LayoutDiagnostics.emit(.dictionaryOriginalWord) }
                else if answers[active.candidate.language.other] == false { LayoutDiagnostics.emit(.dictionaryAlternateUnknown) }
                else { LayoutDiagnostics.emit(.dictionaryNo) }
            }
            correction = nil
            if pending { finishPending() }
            return
        }
        LayoutDiagnostics.emit(isTypo ? .typoFix : (active.candidate.mixed ? .convertMixedPrefix : (active.early ? .earlySwitch : (reason == .pairList ? .convertByPairList : (reason == .letters ? .convertByLetters : .convert)))))
        if !pending { eventQueue.begin(target: target) }
        let operation = self.operation
        correction?.applying = true
        var counts = LayoutReplayCounts()
        let kind: LayoutCorrectionKind = active.command ? .command : (active.early ? .early : (active.candidate.mixed ? .mixed : (isTypo ? .typo : (reason == .pairList ? .pair : .layout))))
        let failure = replaceCorrection(active, kind: kind, counts: &counts)
        let replaced = failure == nil
        guard active.token == generation, operation == self.operation, correction?.id == id else {
            reportCorrection((failure ?? replayFailure(token: active.token, pid: active.pid, language: outputLanguage) ?? .stale).correctionEvent, counts: counts, bundleID: active.bundleID)
            return
        }
        if let reason = correctionCancellation() { cancelPending(reason: reason, counts: counts); return }
        correction = nil
        if replaced {
            if !active.command { BrathEventSender.shared.send(.layoutFixed) }
            if active.early {
                state.earlyCompleted(active.candidate.original, from: active.candidate.language, table: decisionTable)
                learning.automatic(word: active.candidate.original, language: active.candidate.language, separated: false, early: true)
            } else if let table { state.correctionCompleted(active.plan, from: active.candidate.language, table: table, command: active.command) }
            if !active.early {
                if !active.command, isTypo || active.learningInput != nil {
                    if isTypo {
                        learning.automatic(word: decisionTable.string(active.plan.word, in: active.candidate.language), language: active.candidate.language, typo: true)
                    } else if let input = active.learningInput {
                        learning.automatic(word: input.word, language: active.candidate.language, tokenLength: input.tokenLength, separated: input.separated)
                    }
                    if let table {
                        for item in active.plan.tail { learning.continued(by: item.stroke, table: table) }
                    }
                } else { learning.cancel() }
            }
        } else { learning.cancel(); state.reset(reason: .correction); diagnostics.reset(.correction) }
        let recipient = eventQueue.target
        if let trigger = takeQueuedTrigger(operation: operation, current: target), recipient == target {
            if replaced, changesLayout, !IsSecureEventInputEnabled() {
                var replay = LayoutBoundaryReplay()
                if let text = active.early ? decisionTable.string([active.plan.boundary.stroke], in: active.candidate.language.other) : replay.rendered(active.plan.boundary, table: decisionTable, target: active.candidate.language.other).text {
                    let characters = Array(text.utf16)
                    trigger.keyboardSetUnicodeString(stringLength: characters.count, unicodeString: characters)
                }
            }
            guard postHeld(trigger, pid: active.pid) else {
                reportCorrection(.correctionFailedSend, counts: counts, bundleID: active.bundleID)
                return
            }
        }
        reportCorrection(failure?.correctionEvent ?? .applied, counts: counts, bundleID: active.bundleID)
        finishPending(retyping: replaced && changesLayout ? outputLanguage : nil, source: active.candidate.sourceLanguage, closing: active.early ? [] : [active.plan.boundary] + active.plan.tail, early: active.early)
    }
    private func replayFailure(token: Int, pid: Int32?, language: LayoutLanguage) -> LayoutReplayFailure? {
        guard let pid, LayoutFrontmost.authorize(pid) else { return .app }
        if IsSecureEventInputEnabled() { return .secure }
        if token != generation { return .generation }
        if stopped || tapShutdown.isRequested { return .stale }
        if LayoutCurrentSource.shared.value != language { return .layout }
        return nil
    }
    private func selectInputSource(_ language: LayoutLanguage, table: LayoutTable, token: Int, pid: Int32?, source: LayoutLanguage, valid: () -> Bool) -> LayoutReplayFailure? {
        let previous = currentLanguage
        var failure: LayoutReplayFailure?
        let selected = lock.performPrepared(prepare: { table.prepareSelection(language) }, valid: {
            failure = replayFailure(token: token, pid: pid, language: source)
            if failure == nil, !valid() { failure = .stale }
            return failure == nil
        }, perform: { select in
            guard let select else { return false }
            expectedSource = language
            currentLanguage = language
            return select()
        })
        guard let selected else { return failure ?? .stale }
        guard token == generation else { return .generation }
        guard selected else { expectedSource = nil; currentLanguage = previous; return .select }
        return replayFailure(token: token, pid: pid, language: language)
    }
    private func replaceCorrection(_ job: PendingCorrection, kind: LayoutCorrectionKind, counts: inout LayoutReplayCounts) -> LayoutReplayFailure? {
        guard let table else { return .layout }
        var failure: LayoutReplayFailure?
        let language = job.plan.target(from: job.candidate.language)
        LayoutDiagnostics.emitMessage(job.plan.shapeMessage(kind: kind, table: table, target: language, context: job.shapeContext))
        let replaced = lock.unlocked { job.plan.perform(table: table, target: language, select: {
            lock.lock(); defer { lock.unlock() }
            failure = replayFailure(token: job.token, pid: job.pid, language: job.candidate.sourceLanguage)
            guard failure == nil else { return false }
            failure = selectInputSource(language, table: table, token: job.token, pid: job.pid, source: job.candidate.language, valid: { correction?.id == job.id && correction?.applying == true && pending })
            return failure == nil
        }, send: { item in
            lock.lock(); defer { lock.unlock() }
            failure = replayFailure(token: job.token, pid: job.pid, language: language)
            if failure == nil, correction?.id != job.id || correction?.applying != true || !pending { failure = .stale }
            guard failure == nil else { return false }
            let sent = send(item.stroke.code, flags: item.stroke.flags, text: item.text, pid: job.pid, posted: { counts.posted(code: $0, text: $1) })
            if !sent { failure = replayFailure(token: job.token, pid: job.pid, language: language) ?? .send }
            return sent
        }) }
        return replaced ? nil : (failure ?? .stale)
    }
    private func dictionaryKnown(_ text: String, language: LayoutLanguage) -> Bool? {
        guard dictionaries[language] != nil || lexicon.contains(text, language: language) else { return nil }
        return dictionaryCache.known(text, language: language) {
            guard let dictionary = dictionaries[language] else { return false }
            return NSSpellChecker.shared.checkSpelling(of: text, startingAt: 0, language: dictionary, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
        }
    }
    private func known(_ text: String, language: LayoutLanguage) -> Bool {
        if text.utf8.contains(where: { (48...57).contains($0) }) {
            return LayoutTerms.contains(text, language: language) || settings.layoutVocabulary.action(for: text) != nil
        }
        return dictionaryCache.known(text, language: language) {
            if text.count == 1 { return LayoutCandidate.singleLetterWords[language]?.contains(text) ?? false }
            guard let dictionary = dictionaries[language] else { return true }
            return NSSpellChecker.shared.checkSpelling(of: text, startingAt: 0, language: dictionary, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
        }
    }
    private func manual(language: LayoutLanguage) {
        state.resetCaseCycle()
        guard !tapShutdown.isRequested else { return }
        let bundleID = LayoutFrontmost.shared.bundleID
        guard let table else { learning.cancel(); LayoutDiagnostics.emitOutcome(.toggleFailedLayout, counts: LayoutReplayCounts(), bundleID: bundleID); return }
        guard !state.manualBlocked else { learning.cancel(); LayoutDiagnostics.emit(.empty); return }
        guard let fallback = state.manualReplacement(current: language, table: table) else { learning.cancel(); LayoutDiagnostics.emit(.selection); beginSelection(changeCase: false); return }
        let typing = state
        let keepQuotes = keepQuotes
        let excluded = excludedIDs.contains(bundleID ?? "")
        LayoutDiagnostics.emit(state.word.undo == nil && state.earlyPrefix == nil && fallback.renderedWord == nil ? .toggle : .undo)
        armWatchdog()
        let operation = eventQueue.begin(target: target)
        let token = generation
        let pid = LayoutFrontmost.currentPID
        DispatchQueue.main.async { [weak self] in
            var counts = LayoutReplayCounts()
            guard let self else { LayoutDiagnostics.emitOutcome(.toggleFailedStale, counts: counts, bundleID: bundleID); return }
            let manualKnown: ((String, LayoutLanguage) -> Bool)? = self.dictionaries[language] == nil ? nil : { self.known($0, language: $1) }
            let replacement = typing.manualReplacement(current: language, table: table, vocabulary: self.settings.layoutVocabulary, known: manualKnown) ?? fallback
            let learningInput = replacement.replacementText == nil ? typing.learningInput(current: language, table: table) : nil
            self.lock.lock(); defer { self.lock.unlock() }
            guard self.pending, operation == self.operation else {
                LayoutDiagnostics.emitOutcome((self.replayFailure(token: token, pid: pid, language: language) ?? .stale).toggleEvent, counts: counts, bundleID: bundleID)
                return
            }
            if let failure = self.replayFailure(token: token, pid: pid, language: language) {
                LayoutDiagnostics.emitOutcome(failure.toggleEvent, counts: counts, bundleID: bundleID)
                self.invalidate(resetReason: .correction)
                return
            }
            self.manualApplying = true
            let failure = self.replace(replacement, pid: pid, source: language, counts: &counts) ?? self.replayFailure(token: token, pid: pid, language: replacement.target)
            guard operation == self.operation, token == self.generation else {
                LayoutDiagnostics.emitOutcome((failure ?? self.replayFailure(token: token, pid: pid, language: replacement.target) ?? .stale).toggleEvent, counts: counts, bundleID: bundleID)
                return
            }
            self.manualApplying = false
            LayoutDiagnostics.emitOutcome(failure?.toggleEvent ?? .toggleApplied, counts: counts, bundleID: bundleID)
            if failure == nil {
                if replacement.undoesTypo { self.learning.undoTypo() }
                else if let input = learningInput {
                    self.learning.manual(word: input.word, source: language, target: replacement.target, excluded: excluded, closed: input.closed, tokenLength: input.tokenLength, separated: input.separated) { [weak self] word in
                        self?.known(word.lowercased(), language: language) ?? true
                    }
                } else { self.learning.cancel() }
                self.state.manualCompleted(replacement, table: table, keepQuotes: keepQuotes)
                self.diagnostics.reset(.correction)
            } else { self.learning.cancel(); self.state.reset(reason: .correction); self.diagnostics.reset(.correction) }
            self.finishPending(retyping: failure == nil ? replacement.retypingLanguage : nil, source: language, closing: replacement.tail + (replacement.trailingSpace ? [LayoutReplayStroke(LayoutStroke(49))] : []))
        }
    }
    private func changeCase() {
        guard !tapShutdown.isRequested, let language = LayoutCurrentSource.shared.value, let table else { return }
        let pid = LayoutFrontmost.currentPID
        if currentPID != pid || currentLanguage != language {
            invalidate(reason: currentPID != pid ? .appSwitch : .layoutSwitch)
            currentPID = pid
            currentLanguage = language
        }
        learning.cancel()
        guard let change = state.nextCaseChange(current: language, table: table) else {
            invalidate(resetReason: .caseHotkey)
            beginSelection(changeCase: true)
            return
        }
        armWatchdog()
        let operation = eventQueue.begin(target: target)
        let token = generation
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock(); defer { self.lock.unlock() }
            guard self.pending, operation == self.operation, token == self.generation else { return }
            guard self.replayFailure(token: token, pid: pid, language: language) == nil else {
                self.invalidate(resetReason: .caseHotkey)
                return
            }
            self.manualApplying = true
            let success = self.lock.unlocked {
                change.perform { code, text in
                    self.lock.lock(); defer { self.lock.unlock() }
                    guard self.manualApplying, self.pending, operation == self.operation,
                          self.replayFailure(token: token, pid: pid, language: language) == nil else { return false }
                    return self.send(code, text: text, pid: pid)
                }
            }
            guard operation == self.operation, token == self.generation else { return }
            self.manualApplying = false
            if success, self.replayFailure(token: token, pid: pid, language: language) == nil {
                self.state.caseCompleted(change, current: language, table: table)
            } else { self.state.reset(reason: .caseHotkey) }
            self.finishPending()
        }
    }
    private func replace(_ replacement: LayoutReplacement, pid: Int32?, source: LayoutLanguage, counts: inout LayoutReplayCounts) -> LayoutReplayFailure? {
        guard let table else { return .layout }
        let token = generation
        var failure: LayoutReplayFailure?
        LayoutDiagnostics.emitMessage(replacement.shapeMessage(table: table))
        let replaced = lock.unlocked { replacement.perform(table: table, select: { language in
            lock.lock(); defer { lock.unlock() }
            failure = replayFailure(token: token, pid: pid, language: source)
            guard failure == nil else { return false }
            failure = selectInputSource(language, table: table, token: token, pid: pid, source: source, valid: { manualApplying && pending })
            return failure == nil
        }, send: { stroke in
            lock.lock(); defer { lock.unlock() }
            failure = replayFailure(token: token, pid: pid, language: replacement.target)
            if failure == nil, !manualApplying || !pending { failure = .stale }
            guard failure == nil else { return false }
            let sent = send(stroke.code, flags: stroke.flags, pid: pid, posted: { counts.posted(code: $0, text: $1) })
            if !sent { failure = replayFailure(token: token, pid: pid, language: replacement.target) ?? .send }
            return sent
        }, sendText: { stroke, text in
            lock.lock(); defer { lock.unlock() }
            failure = replayFailure(token: token, pid: pid, language: replacement.target)
            if failure == nil, !manualApplying || !pending { failure = .stale }
            guard failure == nil else { return false }
            let sent = send(stroke.code, flags: stroke.flags, text: text, pid: pid, posted: { counts.posted(code: $0, text: $1) })
            if !sent { failure = replayFailure(token: token, pid: pid, language: replacement.target) ?? .send }
            return sent
        }) }
        return replaced ? nil : (failure ?? .stale)
    }
    private func beginSelection(changeCase: Bool) {
        guard !tapShutdown.isRequested else { return }
        guard !busy else { return }
        armWatchdog()
        selectionGate.begin(generation: generation)
        let id = selectionGate.id
        currentLanguage = LayoutCurrentSource.shared.value
        currentPID = target.pid
        let token = generation
        let pid = LayoutFrontmost.currentPID
        let language = LayoutCurrentSource.shared.value
        let keepQuotes = keepQuotes
        DispatchQueue.main.async { [weak self] in
            guard let self, let table = self.table else { return }
            let transaction = LayoutSelection(board: self.selectionPasteboard, synchronize: { [lock = self.lock] work in
                lock.lock(); defer { lock.unlock() }
                work()
            })
            self.lock.lock()
            guard self.selectionGate.prepare(id: id, generation: self.generation) else { self.lock.unlock(); return }
            self.selection = transaction
            self.lock.unlock()
            var outputLanguage: LayoutLanguage?
            var caseChange: LayoutCaseChange?
            transaction.run(valid: { [weak self] in
                guard let self else { return false }
                self.lock.lock(); defer { self.lock.unlock() }
                return !self.stopped && token == self.generation && pid != nil && LayoutFrontmost.authorize(pid) && !IsSecureEventInputEnabled() && LayoutCurrentSource.shared.value == language
            }, send: { [weak self] code in
                guard let self else { return false }
                self.lock.lock(); defer { self.lock.unlock() }
                guard !self.stopped, token == self.generation, !IsSecureEventInputEnabled(), LayoutFrontmost.authorize(pid), LayoutCurrentSource.shared.value == language else { return false }
                return self.send(code, flags: .maskCommand, pid: pid)
            }, transform: { text in
                if changeCase {
                    self.lock.lock(); defer { self.lock.unlock() }
                    let change = self.state.selectionCaseChange(text)
                    caseChange = change
                    return change.text
                }
                let converted = table.convertSelection(text, keepQuotes: keepQuotes)
                outputLanguage = converted.target
                return converted.text
            }, pasted: { [weak self] in
                guard let self, let language else { return }
                self.lock.lock(); defer { self.lock.unlock() }
                guard token == self.generation, !IsSecureEventInputEnabled(), LayoutFrontmost.authorize(pid) else { return }
                if let caseChange { self.state.caseCompleted(caseChange, current: language, table: table) }
                guard let outputLanguage else { return }
                if LayoutCurrentSource.shared.value != outputLanguage {
                    _ = self.selectInputSource(outputLanguage, table: table, token: token, pid: pid, source: language, valid: { self.selectionGate.pending && self.selection === transaction })
                }
            }, completion: { [weak self] in
                guard let self else { return }
                self.lock.lock(); defer { self.lock.unlock() }
                guard self.selectionGate.finish(id: id) else { return }
                self.selection = nil
            })
        }
    }
    private func correctionCancellation() -> LayoutLogEvent? {
        guard let job = correction else { return nil }
        return LayoutCorrectionContext.cancellation(pid: job.pid, currentPID: LayoutFrontmost.currentPID,
            secure: IsSecureEventInputEnabled(), stale: job.token != generation || stopped,
            language: LayoutCurrentSource.shared.value, expected: job.applying ? (currentLanguage ?? job.candidate.sourceLanguage) : job.candidate.sourceLanguage)
    }
    private func takeQueuedTrigger(operation: Int, current: LayoutEventTarget) -> CGEvent? {
        let hadEvents = eventQueue.hasEvents
        let previousOperation = eventQueue.operation
        let trigger = eventQueue.takeTrigger(operation: operation, current: current)
        if eventQueue.operation != previousOperation, hadEvents {
            diagnostics.reset(.eventQueueCancelled)
            LayoutDiagnostics.emitReset(.eventQueueCancelled)
        }
        return trigger
    }
    private func cancelPending(reason: LayoutLogEvent? = nil, resetReason: LayoutEmptyWordReason? = nil, sourceOrigin: LayoutSourceOrigin? = nil, counts: LayoutReplayCounts = LayoutReplayCounts()) {
        defer { if !retainedQueue.isPending { decisionDeadline.cancel() } }
        learning.cancel()
        let original = eventQueue.target
        let cancellation = correctionCancellation() ?? reason ?? .correctionStale
        diagnostics.cancelledQueue(hadEvents: eventQueue.hasEvents, fallback: resetReason ?? .reset(reason))
        let events = eventQueue.cancel(replay: true, current: target)
        generation += 1
        if correction != nil {
            LayoutDiagnostics.emit(cancellation)
            reportCorrection(LayoutReplayFailure.cancellation(cancellation).correctionEvent, counts: counts)
        }
        if selectionPending { LayoutDiagnostics.emit(.selectionContext) }
        correction = nil
        selection = nil
        selectionGate.finish()
        manualApplying = false
        if resetReason == .layoutSwitch || resetReason == nil && cancellation == .correctionLayout {
            LayoutDiagnostics.emitSourceChange(state.resetForLayoutSwitch(via: sourceOrigin ?? LayoutCurrentSource.shared.origin, sourceAvailable: LayoutCurrentSource.shared.value != nil))
        } else { state.reset(reason: resetReason ?? .reset(reason)) }
        option.reset()
        inputContext = false
        if IsSecureEventInputEnabled() { retainedQueue.cancel(); return }
        guard let original else { return }
        replayHeld(events, pid: original.pid)
    }
    private func admitActivation(_ event: CGEvent, interrupted: Bool = false) -> Bool {
        let awaitingActivation = activationGate.waiting
        guard !activationGate.permits(event, activation: LayoutFrontmost.shared.activation,
            retained: retainedQueue.isPending, interrupted: interrupted) else { return true }
        if !awaitingActivation {
            cancelPending(reason: .correctionApp)
            retainedQueue.cancel()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.lock.lock(); defer { self.lock.unlock() }
                LayoutFrontmost.shared.update()
                self.refresh()
                self.activationGate.confirmed()
            }
        }
        if event.type == .keyDown { appResume.passedUntracked() }
        diagnostics.reset(.activationAdmission)
        return false
    }
    private func retainForReplay(_ event: CGEvent) -> Bool {
        guard retainedQueue.isPending else { return false }
        diagnostics.reset(.activationRetained)
        option.reset()
        guard let copy = event.copy() else { retainedQueue.cancel(); state.reset(reason: .retainedCopy); return false }
        return retainedQueue.append(copy, recipient: LayoutFrontmost.shared.activation.retainedRecipient(for: event), state: &state)
    }
    private func replayHeld(_ events: [CGEvent], pid: pid_t?) {
        let recipient = LayoutFrontmost.currentActivation
        guard !events.isEmpty else { return }
        guard pid == recipient.pid, let operation = retainedQueue.begin(events, recipient: recipient) else { diagnostics.reset(.replayRejected); LayoutDiagnostics.emitReset(.replayRejected); return }
        let deliver = { [weak self] in
            guard let self else { return }
            self.lock.lock(); defer { self.lock.unlock() }
            guard let batch = self.retainedQueue.finish(operation: operation, recipient: LayoutFrontmost.currentActivation) else { self.diagnostics.reset(.replayRejected); return }
            var refusalReported = false
            func refused() {
                guard !refusalReported else { return }
                refusalReported = true
                self.diagnostics.reset(.replayRejected)
                LayoutDiagnostics.emitReset(.replayRejected)
            }
            let delivered = LayoutEventDelivery.deliverRetained(batch.events, pid: batch.recipient.pid, operation: operation,
                currentOperation: { self.retainedQueue.operation },
                isMainThread: { Thread.isMainThread }, secure: { IsSecureEventInputEnabled() },
                currentPID: { LayoutFrontmost.currentPID }, activationEpoch: batch.recipient.epoch,
                currentActivationEpoch: { LayoutFrontmost.shared.activation.epoch }) { event, recipient in
                    self.diagnostics.reset(.activationReplay)
                    self.sourceAfterActivationReplay = true
                    if event.type == .flagsChanged {
                        _ = self.option.flags(event.flags, keyCode: UInt16(event.getIntegerValueField(.keyboardEventKeycode)), eligible: false)
                    }
                    if let table = self.table, self.state.replayedEvent(event, table: table, language: self.currentLanguage ?? .english, literal: self.retainedLiteral(event, table: table, ownOnly: false), keepQuotes: self.keepQuotes) {
                        LayoutDiagnostics.emit(.mixedLayout)
                    }
                    if !self.postHeld(event, pid: recipient) { refused() }
                }
            if !delivered, !refusalReported {
                self.heldInputRefused()
                refused()
            }
        }
        if Thread.isMainThread { deliver() } else { DispatchQueue.main.async(execute: deliver) }
    }
    private func finishPending(retyping language: LayoutLanguage? = nil, source: LayoutLanguage? = nil, closing: [LayoutReplayStroke] = [], early: Bool = false) {
        guard Thread.isMainThread else { return }
        guard !tapShutdown.isRequested else { tapShutdown.wake(); return }
        guard !IsSecureEventInputEnabled() else { invalidate(resetReason: .secure); return }
        guard eventQueue.target == target else { invalidate(reason: .appSwitch); return }
        guard LayoutCurrentSource.shared.value == currentLanguage else { invalidate(reason: .layoutSwitch); return }
        let original = target
        let hadEvents = eventQueue.hasEvents
        let previousOperation = eventQueue.operation
        let finished = eventQueue.finishProcessed(operation: operation, current: original)
        if eventQueue.operation != previousOperation, hadEvents {
            diagnostics.reset(.eventQueueCancelled)
            LayoutDiagnostics.emitReset(.eventQueueCancelled)
        }
        guard let batch = finished else { return }
        var refusalReported = false
        func refused(_ reason: LayoutEmptyWordReason) {
            diagnostics.reset(reason)
            guard !refusalReported else { return }
            refusalReported = true
            LayoutDiagnostics.emitReset(reason)
        }
        if let trigger = batch.trigger, !postHeld(trigger, pid: original.pid) { refused(.replayRejected); return }
        if let language, let source, let table {
            var replay = LayoutBoundaryReplay()
            for item in closing { _ = replay.rendered(item, table: table, target: language) }
            for event in batch.events where event.type == .keyDown || event.type == .keyUp {
                guard event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskSecondaryFn]).isEmpty else { continue }
                let stroke = LayoutStroke(UInt16(event.getIntegerValueField(.keyboardEventKeycode)), flags: event.flags).preservingQuote(table: table, language: source, enabled: keepQuotes, literal: retainedLiteral(event, table: table))
                let literal = retainedLiteral(event, table: table) ?? (table.isBoundary(stroke) || stroke.keepsQuote ? table.string([stroke], in: source) : nil)
                var next = replay
                let queued = LayoutReplayStroke(stroke, text: literal)
                let item = early ? LayoutEarlySwitch.rendered(queued, table: table, target: language) : next.rendered(queued, table: table, target: language)
                if event.type == .keyDown { replay = next }
                if let text = item.text {
                    let units = Array(text.utf16)
                    event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                    event.setIntegerValueField(.eventSourceUserData, value: Self.eventTag)
                }
            }
        }
        for event in batch.events {
            guard !IsSecureEventInputEnabled(), LayoutFrontmost.currentPID == original.pid else { heldInputRefused(); refused(.eventQueueCancelled); return }
            if stopped || recording || original.generation != generation {
                refused(.eventQueueCancelled)
                if !postHeld(event, pid: original.pid) { refused(.replayRejected); return }
            } else if pending {
                if !eventQueue.append(event) { heldInputRefused(); refused(.eventQueueCancelled); return }
            }
            else if handle(event.type, event, allowOptionTap: false), !postHeld(event, pid: original.pid) { refused(.replayRejected); return }
        }
    }
    private func retainedLiteral(_ event: CGEvent, table: LayoutTable, ownOnly: Bool = true) -> String? {
        guard !ownOnly || event.getIntegerValueField(.eventSourceUserData) == Self.eventTag,
              event.type == .keyDown || event.type == .keyUp else { return nil }
        var units = [UInt16](repeating: 0, count: 8)
        var count = 0
        event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &count, unicodeString: &units)
        guard count > 0 else { return nil }
        let text = String(decoding: units.prefix(count), as: UTF16.self)
        let stroke = LayoutStroke(UInt16(event.getIntegerValueField(.keyboardEventKeycode)), flags: event.flags)
        let punctuation = text.unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.contains($0) || CharacterSet.symbols.contains($0) }
        return table.isBoundary(stroke) || keepQuotes && text == "\"" || table.isLetter(stroke) && punctuation ? text : nil
    }

    private func reportCorrection(_ event: LayoutLogEvent, counts: LayoutReplayCounts = LayoutReplayCounts(), bundleID: String? = nil) {
        LayoutDiagnostics.emitOutcome(event, counts: counts, bundleID: bundleID ?? correction?.bundleID ?? LayoutFrontmost.shared.bundleID)
    }
    private func heldInputRefused() {
        if correction != nil { reportCorrection(.correctionFailedSend) }
        LayoutHeldInputDelivery.reject(state: &state, correction: &correction)
        cancelAfterHeldRefusal()
    }
    private func cancelAfterHeldRefusal() {
        generation += 1
        _ = eventQueue.cancel(replay: false, current: target)
        retainedQueue.cancel()
        decisionDeadline.cancel()
        learning.cancel()
        manualApplying = false
        option.reset()
        inputContext = false
        diagnostics.reset(.replayRejected)
    }
    @discardableResult private func postHeld(_ event: CGEvent, pid: pid_t?) -> Bool {
        let job = correction
        guard LayoutHeldInputDelivery.deliver(event, state: &state, correction: &correction, send: { post($0, pid: pid) }) else {
            if let job { reportCorrection(.correctionFailedSend, bundleID: job.bundleID) }
            cancelAfterHeldRefusal()
            return false
        }
        return true
    }
    @discardableResult private func post(_ event: CGEvent, pid: pid_t?) -> Bool {
        guard Thread.isMainThread, let pid, !IsSecureEventInputEnabled(), LayoutFrontmost.currentPID == pid else { return false }
        Self.markOwnEvent(event)
        event.post(tap: .cgSessionEventTap)
        return true
    }
    @discardableResult private func send(_ code: UInt16, flags: CGEventFlags = [], text: String? = nil, pid: pid_t?, posted: (UInt16, String?) -> Void = { _, _ in }) -> Bool {
        let recipient = pid
        for down in [true, false] {
            guard LayoutFrontmost.authorize(pid) else { return false }
            guard let event = LayoutReplayStroke(LayoutStroke(code, flags: flags), text: text).event(keyDown: down) else { return false }
            event.flags = flags
            if !post(event, pid: recipient) { return false }
            if down { posted(code, text) }
        }
        return true
    }
    @discardableResult private func recoverTap(_ port: CFMachPort) -> Bool {
        option.reset(clearHeldKeys: true)
        let permitted = lock.unlocked { AXIsProcessTrusted() && CGPreflightListenEventAccess() }
        guard !stopped, tap == port else { return false }
        let recovered = LayoutTapRecovery.recover(permitted: { permitted }, enable: {
            CGEvent.tapEnable(tap: port, enable: true)
        }, enabled: { CGEvent.tapIsEnabled(tap: port) }, retire: { self.retireTap(port, permitted: permitted) })
        spaceHold.setAvailable(recovered)
        if recovered { LayoutDiagnostics.emit(.tapEnabled); failure = nil; DispatchQueue.main.async { [weak self] in self?.onStatusChange?() } }
        return recovered
    }
    private func retireTap(_ port: CFMachPort, permitted knownPermission: Bool? = nil) {
        let permitted = knownPermission ?? lock.unlocked { AXIsProcessTrusted() && CGPreflightListenEventAccess() }
        guard tap == port else { return }
        spaceHold.setAvailable(false)
        LayoutDiagnostics.emit(permitted ? .tapEnable : .tapPermission)
        invalidate()
        failure = permitted ? "Раскладка: перехватчик не включился" : "Раскладка: нужны Универсальный доступ и Мониторинг ввода"
        CGEvent.tapEnable(tap: port, enable: false)
        CFMachPortInvalidate(port)
        tap = nil
        if let tapLoop { CFRunLoopStop(tapLoop) }
        tapLoop = nil
        DispatchQueue.main.async { [weak self] in self?.onStatusChange?() }
    }
}

public final class LayoutFrontmost: @unchecked Sendable {
    public static let shared = LayoutFrontmost()
    private let lock = NSLock()
    private var storedPID: pid_t?
    private var storedBundleID: String?
    private var storedEpoch = 0
    public static func authorize(_ target: pid_t?, actual: () -> pid_t? = { LayoutFrontmost.currentPID }, report: (LayoutLogEvent) -> Void = LayoutDiagnostics.emit) -> Bool {
        guard Thread.isMainThread else { return false }
        guard let target, actual() == target else { report(.appChanged); return false }
        return true
    }
    public static var currentPID: pid_t? {
        if Thread.isMainThread { shared.update() }
        return shared.pid
    }
    public static var currentActivation: LayoutActivation {
        if Thread.isMainThread { shared.update() }
        return shared.activation
    }
    public func update(activated: Bool = false) {
        guard Thread.isMainThread else { return }
        let app = NSWorkspace.shared.frontmostApplication
        lock.lock()
        if activated || storedPID != app?.processIdentifier { storedEpoch += 1 }
        storedPID = app?.processIdentifier
        storedBundleID = app?.bundleIdentifier
        lock.unlock()
    }
    public var activation: LayoutActivation { lock.lock(); defer { lock.unlock() }; return LayoutActivation(pid: storedPID, epoch: storedEpoch) }
    public var pid: pid_t? { lock.lock(); defer { lock.unlock() }; return storedPID }
    public var bundleID: String? { lock.lock(); defer { lock.unlock() }; return storedBundleID }
}
