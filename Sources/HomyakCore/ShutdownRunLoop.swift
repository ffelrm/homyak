import Foundation

@MainActor public enum ShutdownRunLoop {
    public static let modalMode = RunLoop.Mode("NSModalPanelRunLoopMode")

    public static func schedule(after delay: TimeInterval, _ body: @escaping () -> Void) {
        let timer = Timer(timeInterval: max(0.0001, delay), repeats: false) { _ in
            MainActor.assumeIsolated { body() }
        }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: modalMode)
    }
}

@MainActor public final class TerminationReplyGuard {
    private var reply: (() -> Void)?
    private var armed = false
    private var finished = false
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void

    public init(schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = { delay, body in MainActor.assumeIsolated { ShutdownRunLoop.schedule(after: delay, body) } }) {
        self.schedule = schedule
    }

    public func arm(reply: @escaping () -> Void) {
        guard !armed else { return }
        armed = true
        self.reply = reply
        schedule(15) { [weak self] in self?.complete() }
    }

    public func complete() {
        guard armed, !finished else { return }
        finished = true
        let callback = reply
        reply = nil
        callback?()
    }
}
