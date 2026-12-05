import Foundation
import CoreGraphics
import Synchronization

public final class LayoutTapLock {
    private let active = Atomic<Bool>(false)
    private let ownershipKey = "Homyak.layout.lock." + UUID().uuidString
    private let acquire: () -> Void
    private let release: () -> Void
    private var depth = 0
    public var beforeLock: () -> Void = {}
    public var stateIsActive: () -> Bool = { false }
    public var canPassMouse: Bool { !active.load(ordering: .acquiring) }
    public convenience init() {
        let lock = NSRecursiveLock()
        self.init(acquire: { lock.lock() }, release: { lock.unlock() })
    }
    public init(acquire: @escaping () -> Void, release: @escaping () -> Void) {
        self.acquire = acquire
        self.release = release
    }
    public func lock() {
        if Thread.current.threadDictionary[ownershipKey] == nil { beforeLock() }
        acquire()
        active.store(true, ordering: .releasing)
        Thread.current.threadDictionary[ownershipKey] = true
        depth += 1
    }
    public func unlock() {
        if depth == 1 { active.store(stateIsActive(), ordering: .releasing) }
        depth -= 1
        if depth == 0 { Thread.current.threadDictionary.removeObject(forKey: ownershipKey) }
        release()
    }
    public func performPrepared<Prepared, Result>(prepare: () -> Prepared, valid: () -> Bool, perform: (Prepared) -> Result) -> Result? {
        let prepared = unlocked(prepare)
        guard valid() else { return nil }
        return perform(prepared)
    }
    public func unlocked<T>(_ work: () -> T) -> T {
        let held = depth
        for _ in 0..<held { unlock() }
        let result = work()
        for _ in 0..<held { lock() }
        return result
    }
}

public final class LayoutTapInput {
    private let lock: LayoutTapLock
    private let latency: LayoutTapLatency
    public init(lock: LayoutTapLock, latency: LayoutTapLatency = LayoutTapLatency()) {
        self.lock = lock
        self.latency = latency
    }
    public func receive<Result>(type: CGEventType, passthrough: Result, bypass: Bool = false, body: () -> Result) -> Result {
        let started = latency.now()
        defer { latency.finish(type: type, started: started) }
        if bypass { return passthrough }
        if LayoutMouseGesture.cancelsPending(type), lock.canPassMouse { return passthrough }
        lock.lock(); defer { lock.unlock() }
        return body()
    }
}
