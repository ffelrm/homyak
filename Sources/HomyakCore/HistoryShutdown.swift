import Foundation
import os

@MainActor public final class HistoryShutdown {
    public static let shared = HistoryShutdown()
    public private(set) var isAccepting = true
    private var pending = 0
    private var reservations: Set<UUID> = []
    private var finished = false
    private var timeoutScheduled = false
    private var completions: [() -> Void] = []
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void
    private let deliver: (@escaping () -> Void) -> Void
    private let emit: (String) -> Void

    public init(schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = { delay, body in MainActor.assumeIsolated { ShutdownRunLoop.schedule(after: delay, body) } }, deliver: @escaping (@escaping () -> Void) -> Void = { body in MainActor.assumeIsolated { ShutdownRunLoop.schedule(after: 0, body) } }, emit: @escaping (String) -> Void = { message in Logger(subsystem: "local.pult", category: "shutdown").error("\(message, privacy: .public)") }) {
        self.schedule = schedule; self.deliver = deliver; self.emit = emit
    }

    public func accepts(continuing operation: UUID? = nil) -> Bool {
        guard !finished else { return false }
        return isAccepting || operation.map { reservations.contains($0) } == true
    }

    public func begin(continuing operation: UUID? = nil) -> Bool {
        guard accepts(continuing: operation) else { return false }
        pending += 1
        return true
    }

    public func reserve() -> UUID? {
        guard begin() else { return nil }
        let id = UUID()
        reservations.insert(id)
        return id
    }

    public func isPending(_ operation: UUID) -> Bool {
        !finished && reservations.contains(operation)
    }

    public func end(operation: UUID) {
        guard reservations.remove(operation) != nil else { return }
        end()
    }

    public func end() {
        guard pending > 0 else { return }
        pending -= 1
        if !isAccepting && pending == 0 { complete() }
    }

    public func drain(timeout: TimeInterval = 10, completion: @escaping () -> Void) {
        isAccepting = false
        guard !finished else { deliver(completion); return }
        completions.append(completion)
        guard pending > 0 else { complete(); return }
        guard !timeoutScheduled else { return }
        timeoutScheduled = true
        schedule(max(0, timeout)) { [weak self] in
            guard let self, !self.finished else { return }
            self.emit("shutdown drain timeout pending=\(self.pending)")
            self.complete()
        }
    }

    private func complete() {
        guard !finished else { return }
        finished = true
        let callbacks = completions
        completions.removeAll()
        callbacks.forEach { deliver($0) }
    }
}
