import AppKit
import LayoutModule

func layoutTapLatencyChecks() {
    tapEqual(LayoutDiagnostics.slowTapMessage(milliseconds: 25, type: .keyDown), "slow tap 25 ms keyDown")
    tapEqual(LayoutDiagnostics.slowTapMessage(milliseconds: 25, type: .scrollWheel), "slow tap 25 ms scrollWheel")
    let mouse: [CGEventType] = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .leftMouseUp, .rightMouseUp, .otherMouseUp, .scrollWheel]
    tapEqual(LayoutMouseGesture.types, mouse)
    var acquisitions = 0
    var releases = 0
    let clock = 0.0
    var logs: [LayoutLogEvent] = []
    var slow: [String] = []
    var state = LayoutTypingState()
    let lock = LayoutTapLock(acquire: { acquisitions += 1 }, release: { releases += 1 })
    lock.stateIsActive = { !state.strokes.isEmpty || state.overflowed }
    let latency = LayoutTapLatency(now: { clock }, report: { milliseconds, type in
        slow.append(LayoutDiagnostics.slowTapMessage(milliseconds: milliseconds, type: type))
    })
    let input = LayoutTapInput(lock: lock, latency: latency)
    for type in mouse {
        let returned = input.receive(type: type, passthrough: true) { check(false, "idle mouse must bypass all locked processing and logging"); logs.append(.click); return false }
        check(returned)
    }
    tapEqual(acquisitions, 0, "idle scroll and every mouse event acquire no lock")
    check(logs.isEmpty && slow.isEmpty)
    lock.lock()
    state.keyDown(LayoutStroke(0), letter: true)
    lock.unlock()
    check(!lock.canPassMouse)
    input.receive(type: .scrollWheel, passthrough: ()) {
        check(!state.strokes.isEmpty)
        state.reset()
        logs.append(.click)
    }
    tapEqual(acquisitions, 2, "scroll with a word follows the locked reset path")
    check(state.strokes.isEmpty && lock.canPassMouse)
    tapEqual(logs, [.click])
    input.receive(type: .scrollWheel, passthrough: ()) { check(false) }
    tapEqual(acquisitions, 2)
    tapEqual(logs, [.click], "subsequent idle scroll does not log")
    input.receive(type: .keyDown, passthrough: ()) {}
    input.receive(type: .tapDisabledByTimeout, passthrough: ()) {}
    tapEqual(acquisitions, 4, "keyboard and recovery always use the original locked path")
    tapEqual(acquisitions, releases)
    layoutMouseContentionChecks()
    layoutMouseMirrorChecks()
    layoutSlowTapChecks()
    layoutPreparedEffectChecks()
}

private func layoutMouseContentionChecks() {
    for type in [CGEventType.leftMouseDown, .scrollWheel, .leftMouseDragged, .leftMouseUp] {
        var clock = 0.0
        var delayed = false
        var owned = false
        var acquisitions = 0
        var order: [String] = []
        let lock = LayoutTapLock(acquire: {
            acquisitions += 1
            if delayed {
                clock += 0.050
                order.append("owner completed")
            }
            owned = true
        }, release: { owned = false })
        let target = LayoutEventTarget(pid: 100, generation: 1)
        let recipient = LayoutActivation(pid: 100, epoch: 1)
        var queue = LayoutEventQueue<String>()
        var retained = LayoutRetainedQueue<String>()
        var selection = LayoutSelectionGate()
        lock.stateIsActive = { queue.isPending || retained.isPending || selection.pending }
        lock.lock()
        let operation = queue.begin(target: target, trigger: "boundary")
        check(queue.append("held key"))
        check(selection.begin(generation: 1))
        lock.unlock()
        delayed = true
        let input = LayoutTapInput(lock: lock, latency: LayoutTapLatency(now: { clock }, report: { _, _ in }))
        let returned = input.receive(type: type, passthrough: true) {
            check(owned)
            check(clock >= 0.050, "active mouse waits for the owner without a ten millisecond cutoff")
            order.append("cancel")
            selection.finish()
            let events = queue.cancel(replay: true, current: target)
            check(retained.begin(events, recipient: recipient) != nil)
            var typing = LayoutTypingState()
            check(retained.append("mouse", recipient: recipient, state: &typing))
            return false
        }
        check(!returned, "the original retained path suppresses mouse until ordered replay")
        tapEqual(acquisitions, 2)
        check(!selection.pending && !queue.isPending)
        check(queue.finish(operation: operation, current: target) == nil)
        check(!lock.canPassMouse, "retained replay keeps the mirror active")
        delayed = false
        lock.lock()
        guard let batch = retained.finish(operation: retained.operation, recipient: recipient) else { check(false); lock.unlock(); continue }
        check(LayoutEventDelivery.deliverRetained(batch.events, pid: recipient.pid, operation: retained.operation,
            currentOperation: { retained.operation }, isMainThread: { true }, secure: { false }, currentPID: { recipient.pid },
            activationEpoch: recipient.epoch, currentActivationEpoch: { recipient.epoch }) { event, _ in order.append(event) })
        lock.unlock()
        tapEqual(order, ["owner completed", "cancel", "boundary", "held key", "mouse"], "held input is replayed before the original mouse event")
        check(lock.canPassMouse)
        tapEqual(LayoutEventRoute.route(type, pid: 100), .session)
        tapEqual(LayoutEventRoute.route(.keyDown, pid: 100), .application(100))
    }
}

private func layoutMouseMirrorChecks() {
    var nativeDepth = 0
    var active = false
    var prepared = 0
    var publishedBeforeRelease = false
    var lock: LayoutTapLock!
    lock = LayoutTapLock(acquire: { nativeDepth += 1 }, release: {
        if nativeDepth == 1, !active { publishedBeforeRelease = lock.canPassMouse }
        nativeDepth -= 1
    })
    lock.beforeLock = {
        tapEqual(nativeDepth, 0, "TIS refresh runs outside all recursive acquisitions")
        prepared += 1
    }
    lock.stateIsActive = { active }
    check(lock.canPassMouse, "an idle read before admission linearizes before the next operation")
    lock.lock()
    check(!lock.canPassMouse, "operation admission publishes true before caller mutations")
    lock.lock()
    active = true
    active = false
    lock.unlock()
    check(!lock.canPassMouse, "nested unlock and intermediate empty state cannot publish idle")
    lock.unlock()
    check(lock.canPassMouse && publishedBeforeRelease)
    tapEqual(prepared, 1)
    lock.lock()
    active = true
    lock.unlocked {
        tapEqual(nativeDepth, 0)
        check(!lock.canPassMouse, "live state survives releasing the lock for slow work")
    }
    tapEqual(nativeDepth, 1)
    check(!lock.canPassMouse)
    active = false
    lock.unlock()
    check(lock.canPassMouse)
    lock = nil
}

private func layoutSlowTapChecks() {
    var clock = 0.0
    var delay = 0.0
    var active = false
    var reports: [(Int, CGEventType)] = []
    let lock = LayoutTapLock(acquire: { clock += delay }, release: {})
    lock.stateIsActive = { active }
    let latency = LayoutTapLatency(now: { clock }, report: { reports.append(($0, $1)) })
    let input = LayoutTapInput(lock: lock, latency: latency)
    lock.lock(); active = true; lock.unlock()
    delay = 0.025
    input.receive(type: .scrollWheel, passthrough: ()) { active = false }
    tapEqual(reports.count, 1)
    tapEqual(reports.first?.1, .scrollWheel)
    check((reports.first?.0 ?? 0) >= 24, "receive latency includes blocking mouse lock acquisition")
    input.receive(type: .keyDown, passthrough: ()) { clock += 0.050 }
    tapEqual(reports.count, 1, "slow events share one rate limit")
    clock = 1.1
    delay = 0
    input.receive(type: .keyUp, passthrough: ()) { clock += 0.030 }
    tapEqual(reports.count, 2)
    tapEqual(reports.last?.1, .keyUp)
    clock = 3
    input.receive(type: .flagsChanged, passthrough: ()) { clock += 0.019 }
    tapEqual(reports.count, 2)
}

private func layoutPreparedEffectChecks() {
    for cancellation in ["none", "generation", "operation", "application", "source", "secure", "stopped"] {
        var depth = 0
        var generation = 1
        var operation = true
        var pid = 100
        var source = LayoutLanguage.english
        var secure = false
        var stopped = false
        var selections = 0
        var posts = 0
        var order: [String] = []
        let lock = LayoutTapLock(acquire: { depth += 1 }, release: { depth -= 1 })
        lock.stateIsActive = { operation }
        lock.lock()
        lock.lock()
        let result = lock.performPrepared(prepare: { () -> (() -> Bool) in
            tapEqual(depth, 0, "source preparation releases every recursive acquisition")
            order.append("prepare")
            lock.lock()
            switch cancellation {
            case "generation": generation += 1; operation = false
            case "operation": operation = false
            case "application": pid = 200
            case "source": source = .russian
            case "secure": secure = true
            case "stopped": stopped = true
            default: break
            }
            lock.unlock()
            return {
                tapEqual(depth, 2, "source selection stays in the validation critical section")
                order.append("select")
                selections += 1
                return true
            }
        }, valid: {
            tapEqual(depth, 2, "validation restores the original recursive depth")
            order.append("validate")
            return generation == 1 && operation && pid == 100 && source == .english && !secure && !stopped
        }, perform: { select in
            guard select() else { return false }
            tapEqual(depth, 2)
            posts += 1
            return true
        })
        tapEqual(depth, 2)
        tapEqual(selections, cancellation == "none" ? 1 : 0, "cancelled preparation must never switch source")
        tapEqual(posts, cancellation == "none" ? 1 : 0)
        tapEqual(result, cancellation == "none" ? true : nil)
        tapEqual(order, cancellation == "none" ? ["prepare", "validate", "select"] : ["prepare", "validate"])
        lock.unlock()
        lock.unlock()
        tapEqual(depth, 0)
    }
}

private func tapEqual<Value: Equatable>(_ actual: Value, _ expected: Value, _ message: String = "") {
    check(actual == expected, "\(message): \(actual) != \(expected)")
}
