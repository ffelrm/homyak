import AppKit
import ScreenshotModule

@MainActor func screenshotModalChecks(image: CGImage) throws {
    var attempts: [UUID] = [], reasons: [ShotFinishReason] = [], closed: [Bool] = []
    var copies = 0, hidden = 0, recovered = 0
    var copySucceeds = true, requiresHide = true, sessionHiddenBeforeCopy = false
    let session = ShotSession(prepare: {
        check(sessionHiddenBeforeCopy || !requiresHide)
        return Data([7])
    }, copy: { data, transient in
        check(!transient)
        expectEqual(data, Data([7])); copies += 1; return copySucceeds
    }, changeCount: { copies }, contains: { _ in true })
    session.onReactivate = { attempts.append($0); sessionHiddenBeforeCopy = false }
    session.onReactivated = { recovered += 1 }
    session.onFinish = { reasons.append($0) }
    session.onHide = { hidden += 1; sessionHiddenBeforeCopy = true }
    session.onClose = { closed.append($0) }
    var stabilityChecks: [(UUID, TimeInterval)] = []
    session.onCheckStability = { stabilityChecks.append(($0, $1)) }
    func fail(at time: TimeInterval, application: ShotActivationKind = .background) throws {
        session.checkActivation(try require(attempts.last), isActive: false, at: time, application: application)
    }
    func succeed(at time: TimeInterval) throws -> UUID {
        session.checkActivation(try require(attempts.last), isActive: true, at: time)
        return try require(session.stabilityID)
    }

    session.begin(); session.selected()
    session.deactivate(for: .regular)
    check(!session.isOpen); expectEqual(copies, 1); expectEqual(hidden, 1)
    expectEqual(attempts.count, 0); expectEqual(closed, [false]); expectEqual(reasons, [.regularApplication])
    session.begin(); session.deactivate(for: .regular)
    check(!session.isOpen); expectEqual(copies, 1); expectEqual(attempts.count, 0)

    session.begin(); session.selected(); session.deactivate()
    let pending = try require(attempts.last)
    let beforeRegular = attempts.count
    session.deactivate(for: .regular)
    check(!session.isOpen); expectEqual(copies, 2); expectEqual(attempts.count, beforeRegular)
    session.checkActivation(pending, isActive: false, at: 1)
    expectEqual(copies, 2); expectEqual(attempts.count, beforeRegular)

    session.begin(); session.selected(); session.activate()
    let initialCount = attempts.count
    try fail(at: 2, application: .regular)
    check(!session.isOpen); expectEqual(attempts.count, initialCount)
    expectEqual(reasons.last, .regularApplication)

    session.begin(); session.selected(); session.deactivate()
    let first = try require(attempts.last)
    let failedCount = attempts.count
    let previousFailedCopies = copies
    try fail(at: 10)
    check(session.isOpen && !session.isSuspended); expectEqual(attempts.count, failedCount + 1)
    session.checkActivation(first, isActive: false, at: 10.1)
    expectEqual(attempts.count, failedCount + 1)
    try fail(at: 10.3)
    check(session.isOpen); expectEqual(copies, previousFailedCopies)
    let third = try require(attempts.last)
    try fail(at: 10.6)
    check(!session.isOpen); expectEqual(copies, previousFailedCopies + 1)
    expectEqual(attempts.count, failedCount + 2); expectEqual(reasons.last, .activationFailed)
    session.checkActivation(third, isActive: false, at: 10.7)
    expectEqual(copies, previousFailedCopies + 1)

    session.begin(); session.selected()
    let pendingCount = attempts.count, pendingCopies = copies
    session.deactivate()
    let stalePending = try require(attempts.last)
    session.deactivate(); session.deactivate()
    check(session.isOpen && !session.isSuspended)
    expectEqual(attempts.count, pendingCount + 3); expectEqual(copies, pendingCopies)
    session.checkActivation(stalePending, isActive: true, at: 20)
    check(session.stabilityID == nil)
    session.deactivate()
    check(!session.isOpen); expectEqual(attempts.count, pendingCount + 3)
    expectEqual(copies, pendingCopies + 1); expectEqual(reasons.last, .activationFailed)

    session.begin(); session.selected()
    let recoveredCount = recovered, successCount = attempts.count
    for time in [30.0, 30.4, 30.8] {
        session.deactivate()
        let stability = try succeed(at: time)
        expectEqual(stabilityChecks.last?.0, stability); expectEqual(stabilityChecks.last?.1, 2)
        check(session.isOpen && !session.isSuspended)
    }
    expectEqual(recovered, recoveredCount + 3)
    session.deactivate()
    check(!session.isOpen); expectEqual(attempts.count, successCount + 3)

    session.begin(); session.selected()
    for time in [40.0, 40.5, 41.0] { session.deactivate(); _ = try succeed(at: time) }
    let stable = try require(session.stabilityID)
    session.checkStableActivation(stable, isActive: true, at: 42.999)
    expectEqual(session.stabilityID, stable)
    check(try require(stabilityChecks.last).1 > 0)
    session.checkStableActivation(stable, isActive: true, at: 43)
    check(session.stabilityID == nil)
    let renewedCount = attempts.count
    session.deactivate()
    session.checkStableActivation(stable, isActive: true, at: 100)
    session.deactivate(); session.deactivate()
    check(session.isOpen); expectEqual(attempts.count, renewedCount + 3)
    session.deactivate()
    check(!session.isOpen); expectEqual(attempts.count, renewedCount + 3)

    session.begin(); session.selected(); session.deactivate()
    let stableRegular = try succeed(at: 50)
    let beforeStableRegular = attempts.count
    session.checkStableActivation(stableRegular, isActive: false, at: 52, application: .regular)
    check(!session.isOpen); expectEqual(reasons.last, .regularApplication)
    expectEqual(attempts.count, beforeStableRegular)

    session.begin(); session.selected(); session.deactivate()
    copySucceeds = false
    try fail(at: 60); try fail(at: 60.3); try fail(at: 60.6)
    check(session.isOpen && session.isSuspended)
    let attemptCount = attempts.count
    session.deactivate(); expectEqual(attempts.count, attemptCount)
    check(session.resume())
    copySucceeds = true; requiresHide = false
    _ = session.finish(reason: .done)
    check(!session.isOpen)
    requiresHide = true

    var cancellations: [ShotFinishReason] = []
    var escapeRegistered = false
    session.onCaptureCancelled = { reason in escapeRegistered = false; cancellations.append(reason) }
    for reason in [ShotFinishReason.displaySleep, .sessionInactive] {
        let captureID = session.startCapture(); escapeRegistered = true
        let cancellationCount = cancellations.count, captureAttempts = attempts.count, captureCopies = copies
        session.deactivate(for: .regular); session.deactivate(for: .background)
        expectEqual(session.captureID, captureID); check(escapeRegistered)
        expectEqual(attempts.count, captureAttempts)
        session.suspend(reason: reason)
        check(session.captureID == nil); check(!escapeRegistered); check(!session.isOpen)
        check(!session.completeCapture(captureID)); expectEqual(copies, captureCopies)
        expectEqual(cancellations.count, cancellationCount + 1); expectEqual(cancellations.last, reason)
        session.suspend(reason: reason); session.cancelCapture()
        expectEqual(cancellations.count, cancellationCount + 1)
        let nextCapture = session.startCapture()
        check(!session.completeCapture(captureID)); check(session.completeCapture(nextCapture))
    }
    for reason in [ShotFinishReason.displayDisconnected, .displaySleep, .sessionInactive] {
        session.begin(); session.selected(); session.deactivate()
        let pending = try require(attempts.last)
        session.suspend(reason: reason)
        check(!session.isOpen); expectEqual(closed.last, false); expectEqual(reasons.last, reason)
        session.checkActivation(pending, isActive: false, at: 70)
        check(!session.isOpen)
    }
    requiresHide = false
    let selection = ShotState(selection: CGRect(x: 10, y: 10, width: 20, height: 15))
    for action in [ShotFinishReason.escape, .done, .returnKey, .outside, .save] {
        session.begin(); session.selected()
        let editor = ShotEditorView(image: image, size: CGSize(width: 100, height: 80), scale: 1, state: selection)
        editor.onFinish = { _ = session.finish(reason: $0) }
        let previousCopies = copies
        switch action {
        case .done:
            let toolbar = try require(editor.subviews.first { $0 is NSVisualEffectView })
            let button = try require(toolbar.subviews.compactMap { $0 as? NSButton }.first { $0.title == "Скопировать ⌃C" })
            button.performClick(nil)
        case .outside:
            let event = try require(NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 90, y: 70), modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            editor.mouseDown(with: event)
        default:
            let code: UInt16 = action == .escape ? 53 : action == .save ? 1 : 36
            let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: action == .save ? .control : [], timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
            editor.keyDown(with: event)
        }
        check(!session.isOpen); expectEqual(copies, previousCopies + 1)
        expectEqual(reasons.last, action); expectEqual(closed.last, true)
    }
    session.begin()
    let editor = ShotEditorView(image: image, size: CGSize(width: 100, height: 80), scale: 1)
    editor.onFinish = { _ = session.finish(reason: $0) }
    let escape = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 53))
    let previousCopies = copies
    editor.keyDown(with: escape)
    check(!session.isOpen); expectEqual(copies, previousCopies)

    session.begin(); session.selected()
    let textEditor = ShotEditorView(image: image, size: CGSize(width: 100, height: 80), scale: 1, state: selection)
    textEditor.onFinish = { _ = session.finish(reason: $0) }
    textEditor.beginText(at: CGPoint(x: 12, y: 12), value: "test")
    let enter = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    textEditor.keyDown(with: enter)
    check(session.isOpen); expectEqual(textEditor.state.annotations.last?.text, "test")
    textEditor.keyDown(with: enter)
    check(!session.isOpen); expectEqual(reasons.last, .returnKey)

    session.begin(); session.selected()
    let panelEditor = ShotEditorView(image: image, size: CGSize(width: 720, height: 300), scale: 1, state: ShotState(selection: CGRect(x: 50, y: 150, width: 620, height: 100)))
    panelEditor.onFinish = { _ = session.finish(reason: $0) }
    let panel = try require(panelEditor.subviews.first { $0 is NSVisualEffectView })
    let thin = try require(panel.subviews.compactMap { $0 as? NSSegmentedControl }.first)
    let swatch = try require(panel.subviews.compactMap { $0 as? NSButton }.first { $0.action == NSSelectorFromString("chooseColor:") })
    check(!thin.isEnabled && !swatch.isEnabled)
    let thinPoint = panel.convert(CGPoint(x: thin.frame.minX + 34, y: thin.frame.midY), to: panelEditor)
    let swatchPoint = panel.convert(CGPoint(x: swatch.frame.midX, y: swatch.frame.midY), to: panelEditor)
    let gapPoint = panel.convert(CGPoint(x: 4, y: 48), to: panelEditor)
    for point in [thinPoint, swatchPoint, gapPoint] {
        check(!panelEditor.state.selection.contains(point))
        let hit = try require(panelEditor.hitTest(point))
        check(hit === panel || hit.isDescendant(of: panel))
        let down = try require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        hit.mouseDown(with: down)
        check(session.isOpen, "a click on the screenshot panel never closes the screenshot")
    }
    _ = session.finish(reason: .escape)
}
