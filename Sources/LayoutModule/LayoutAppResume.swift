import Foundation

public struct LayoutAppResume {
    public static let clickWindow: TimeInterval = 1
    public static let capacity = 256
    private enum Leave: Equatable {
        case commandTab(pid: pid_t, startKnown: Bool)
        case click(pid: pid_t, startKnown: Bool, at: TimeInterval)
    }
    private var known: Set<pid_t> = []
    private var current: pid_t?
    private var leave: Leave?
    private var untracked = false
    public init(current: pid_t? = nil) { self.current = current }
    public func remembers(_ pid: pid_t) -> Bool { known.contains(pid) }
    public mutating func commandTab(from pid: pid_t?, startKnown: Bool) {
        guard let pid else { leave = nil; return }
        if case .commandTab(pid, _)? = leave { return }
        leave = .commandTab(pid: pid, startKnown: startKnown)
    }
    public mutating func click(in pid: pid_t?, startKnown: Bool, now: TimeInterval) {
        leave = pid.map { .click(pid: $0, startKnown: startKnown, at: now) }
    }
    public mutating func typed() { leave = nil }
    public mutating func forget(_ pid: pid_t) {
        known.remove(pid)
        if current == pid { current = nil }
        switch leave {
        case .commandTab(pid, _)?, .click(pid, _, _)?: leave = nil
        default: break
        }
    }
    public mutating func passedUntracked() { untracked = true }
    public mutating func switched(from previous: pid_t?, to pid: pid_t?, startKnown: Bool, now: TimeInterval) -> Bool {
        defer { leave = nil; untracked = false }
        guard pid != current else { return false }
        guard previous == current else {
            if let previous { known.remove(previous) }
            if let current { known.remove(current) }
            current = pid
            return false
        }
        var left = startKnown
        var viaCommandTab = false
        switch leave {
        case let .commandTab(owner, value)? where owner == previous:
            left = value
            viaCommandTab = true
        case let .click(owner, value, at)? where owner == previous && now >= at && now - at <= Self.clickWindow:
            left = value
        default:
            break
        }
        if let previous {
            if left { known.insert(previous) } else { known.remove(previous) }
            if known.count > Self.capacity { known.removeAll() }
        }
        current = pid
        guard viaCommandTab, !untracked, let pid else { return false }
        return known.contains(pid)
    }
}
