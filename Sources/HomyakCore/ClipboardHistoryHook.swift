import Foundation

public final class ClipboardHistoryHook: @unchecked Sendable {
    public static let shared = ClipboardHistoryHook()
    private let lock = NSLock()
    private var registration: UUID?
    private var handler: ((@escaping () -> Void) -> Void)?
    private var screenshotRegistration: UUID?
    private var screenshotHandler: ((String?, Int, Data, Bool, UUID?) -> Bool)?
    private var fileRegistration: UUID?
    private var fileHandler: ((String?, Int, URL, UUID?) -> Bool)?

    public init() {}

    public func register(_ handler: @escaping () -> Void) -> UUID {
        lock.lock(); defer { lock.unlock() }
        let id = UUID()
        registration = id
        self.handler = { done in handler(); done() }
        return id
    }

    public func registerCapture(_ handler: @escaping (@escaping () -> Void) -> Void) -> UUID {
        lock.lock(); defer { lock.unlock() }
        let id = UUID()
        registration = id
        self.handler = handler
        return id
    }

    public func unregister(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        if screenshotRegistration == id {
            screenshotRegistration = nil
            screenshotHandler = nil
        }
        if fileRegistration == id {
            fileRegistration = nil
            fileHandler = nil
        }
        guard registration == id else { return }
        registration = nil
        handler = nil
    }

    public func registerScreenshot(_ handler: @escaping (String?, Int, Data) -> Bool) -> UUID {
        lock.lock(); defer { lock.unlock() }
        let id = UUID()
        screenshotRegistration = id
        screenshotHandler = { source, count, png, _, _ in handler(source, count, png) }
        return id
    }

    public func registerOwnedScreenshot(_ handler: @escaping (String?, Int, Data, Bool, UUID?) -> Bool) -> UUID {
        lock.lock(); defer { lock.unlock() }
        let id = UUID()
        screenshotRegistration = id
        screenshotHandler = handler
        return id
    }

    public func registerOwnedScreenshot(_ handler: @escaping (String?, Int, Data, Bool) -> Bool) -> UUID {
        registerOwnedScreenshot { source, count, png, owned, _ in handler(source, count, png, owned) }
    }

    public func captureScreenshot(sourceBundleID: String?, changeCount: Int, png: Data, owned: Bool = false, operation: UUID? = nil) -> Bool {
        lock.lock()
        let handler = screenshotHandler
        lock.unlock()
        return handler?(sourceBundleID, changeCount, png, owned, operation) ?? false
    }

    public func registerOwnedFile(_ handler: @escaping (String?, Int, URL, UUID?) -> Bool) -> UUID {
        lock.lock(); defer { lock.unlock() }
        let id = UUID()
        fileRegistration = id
        fileHandler = handler
        return id
    }

    public func captureFile(sourceBundleID: String?, changeCount: Int, url: URL, operation: UUID? = nil) -> Bool {
        lock.lock()
        let handler = fileHandler
        lock.unlock()
        return handler?(sourceBundleID, changeCount, url, operation) ?? false
    }

    public func captureCurrent(completion: @escaping () -> Void = {}) {
        lock.lock()
        let handler = handler
        lock.unlock()
        if let handler { handler(completion) } else { completion() }
    }
}
