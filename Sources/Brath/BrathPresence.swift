import AppKit
import BrathArt
import BrathCore
import BrathProtocol

@MainActor
public final class BrathPresence: NSObject, NSApplicationDelegate {
    private var director: BrathDirector!
    private var panel: NotchWindow?
    private var status: StatusFallback?
    private var timer: Timer?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var distributedObservers: [NSObjectProtocol] = []
    private var locked = false
    private var displaySleeping = false
    private var machineSleeping = false
    private let peekImmediately: Bool

    public init(peekImmediately: Bool = false) {
        self.peekImmediately = peekImmediately
        super.init()
    }

    public static func idleSeconds(using read: (CGEventSourceStateID, CGEventType) -> TimeInterval = { CGEventSource.secondsSinceLastEventType($0, eventType: $1) }) -> TimeInterval {
        read(.combinedSessionState, CGEventType(rawValue: UInt32.max)!)
    }

    public static func notch(frame: CGRect, left: CGRect?, right: CGRect?) -> CGRect? {
        guard let left, let right, !left.isEmpty, !right.isEmpty,
              left.maxX < right.minX, left.height > 0, right.height > 0 else { return nil }
        let height = min(left.height, right.height, 32)
        let rect = CGRect(x: left.maxX, y: frame.maxY - height, width: right.minX - left.maxX, height: height)
        guard frame.contains(rect) else { return nil }
        return rect
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        let now = ProcessInfo.processInfo.systemUptime
        director = BrathDirector(now: now, peekImmediately: peekImmediately)
        observeEvents()
        observeSystem()
        relocate()
        step()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    public func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        status?.shutdown()
        for (center, observer) in observers { center.removeObserver(observer) }
        for observer in distributedObservers { DistributedNotificationCenter.default().removeObserver(observer) }
    }

    private func observeEvents() {
        let center = DistributedNotificationCenter.default()
        for event in BrathEvent.allCases {
            let rawValue = event.rawValue
            distributedObservers.append(center.addObserver(forName: event.notificationName, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let event = BrathEvent(rawValue: rawValue) else { return }
                    BrathLog.logger.notice("event \(event.rawValue, privacy: .public)")
                    if event == .quit { NSApplication.shared.terminate(nil); return }
                    self.step()
                    self.apply(self.director.handle(event, at: ProcessInfo.processInfo.systemUptime))
                }
            })
        }
        for (name, value) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            distributedObservers.append(center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.locked = value; self?.step() }
            })
        }
    }

    private func observeSystem() {
        observe(NotificationCenter.default, NSApplication.didChangeScreenParametersNotification) { [weak self] in self?.relocate() }
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.screensDidSleepNotification) { [weak self] in self?.displaySleeping = true; self?.step() }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { [weak self] in self?.displaySleeping = false; self?.step() }
        observe(workspace, NSWorkspace.willSleepNotification) { [weak self] in
            self?.machineSleeping = true
            self?.step()
        }
        observe(workspace, NSWorkspace.didWakeNotification) { [weak self] in self?.machineSleeping = false; self?.step() }
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification) { [weak self] in self?.locked = true; self?.step() }
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { [weak self] in self?.locked = false; self?.step() }
        observe(workspace, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification) { [weak self] in self?.updateMotion() }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, action: @escaping @MainActor () -> Void) {
        let observer = center.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { action() }
        }
        observers.append((center, observer))
    }

    private func relocate() {
        let now = ProcessInfo.processInfo.systemUptime
        apply(director.screensChanged(at: now))
        panel?.close()
        panel = nil
        status?.shutdown()
        status = nil
        let screens = NSScreen.screens.map { screen in
            (frame: screen.frame, notch: Self.notch(frame: screen.frame, left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea))
        }
        switch BrathDirector.home(screens: screens) {
        case .notch(let notch):
            let window = NotchWindow(notch: notch)
            window.onHover = { [weak self] inside in
                guard let self else { return }
                self.apply(self.director.hover(inside, at: ProcessInfo.processInfo.systemUptime))
            }
            panel = window
        case .menuBar:
            status = StatusFallback()
        }
        updateMotion()
        if !locked && !displaySleeping && !machineSleeping && !screens.isEmpty { apply([.show]) }
        panel?.animate(now: now)
        status?.animate(now: now)
    }

    private func updateMotion() {
        director.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel?.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        status?.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func apply(_ cues: [BrathCue]) {
        let now = ProcessInfo.processInfo.systemUptime
        for cue in cues {
            BrathLog.cue(cue)
            panel?.apply(cue, now: now)
            status?.apply(cue, now: now)
        }
    }

    private func step() {
        let now = ProcessInfo.processInfo.systemUptime
        if let panel, panel.isVisible && panel.isOnActiveSpace {
            let returnDue = director.hoverReturnDeadline.map { now >= $0 } ?? false
            panel.pollHover(location: NSEvent.mouseLocation, now: now, force: returnDue)
        }
        apply(director.tick(now: now, idleSeconds: Self.idleSeconds(), locked: locked || displaySleeping || machineSleeping))
        panel?.animate(now: now)
        status?.animate(now: now)
    }
}
