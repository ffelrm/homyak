import Foundation

public final class QuietPasteboard: @unchecked Sendable {
    public static let shared = QuietPasteboard()
    private let lock = NSLock()
    private var active = false
    private var lastCount: Int?
    public init() {}
    @discardableResult public func begin() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !active else { return false }
        active = true
        return true
    }
    public func record(_ count: Int) { lock.lock(); lastCount = count; lock.unlock() }
    public func end() { lock.lock(); active = false; lock.unlock() }
    public func consumeChange(_ count: Int, previous: inout Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !active else { return false }
        let changed = count != previous
        previous = count
        return changed && count != lastCount
    }
    public func shouldSkip(_ count: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return active || count == lastCount
    }
}
