import Foundation
import os

public enum HomyakAction: String, Sendable {
    case screenshot, copy, paste, history
}

public final class MainStallWatchdog: @unchecked Sendable {
    public static let shared = MainStallWatchdog()
    private let lock = NSLock()
    private let now: () -> TimeInterval
    private let enqueue: (@escaping () -> Void) -> Void
    private let emit: (String) -> Void
    private var timer: DispatchSourceTimer?
    private var pending = false
    private var action: HomyakAction?
    private var lastReport = -Double.infinity

    public init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, enqueue: @escaping (@escaping () -> Void) -> Void = { body in DispatchQueue.main.async(execute: body) }, emit: @escaping (String) -> Void = { message in Logger(subsystem: "local.pult", category: "responsiveness").notice("\(message, privacy: .public)") }) {
        self.now = now; self.enqueue = enqueue; self.emit = emit
    }

    public func start() {
        lock.lock(); defer { lock.unlock() }
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "local.pult.main-watchdog", qos: .utility))
        timer.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250), leeway: .milliseconds(10))
        timer.setEventHandler { [weak self] in self?.probe() }
        self.timer = timer
        timer.resume()
    }

    public func record(_ action: HomyakAction) {
        lock.lock(); self.action = action; lock.unlock()
    }

    public func probe() {
        lock.lock()
        guard !pending else { lock.unlock(); return }
        pending = true
        let sent = now()
        let action = self.action
        lock.unlock()
        enqueue { [weak self] in
            guard let self else { return }
            let received = self.now()
            self.lock.lock()
            self.pending = false
            let delay = received - sent
            let report = delay > 0.25 && received - self.lastReport >= 5
            if report { self.lastReport = received }
            self.lock.unlock()
            if report {
                self.emit("main stall \(Int(delay * 1000)) ms" + (action.map { " action=\($0.rawValue)" } ?? ""))
            }
        }
    }

    deinit { timer?.cancel() }
}
