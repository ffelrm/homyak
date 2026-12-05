import Foundation

@MainActor public protocol UpdateControlling: AnyObject {
    func setAutomaticUpdatesEnabled(_ enabled: Bool)
    func checkForUpdates()
    func installNow()
}

@MainActor public final class UpdatePreferences {
    public static let shared = UpdatePreferences()
    public static let statusDidChange = Notification.Name("HomyakUpdateStatusDidChange")
    public var status = "" {
        didSet { NotificationCenter.default.post(name: Self.statusDidChange, object: self) }
    }
    public var isReady = false {
        didSet { if oldValue != isReady { notifyStatusChange() } }
    }
    public var canInstallImmediately = true {
        didSet { if oldValue != canInstallImmediately { notifyStatusChange() } }
    }
    private func notifyStatusChange() {
        NotificationCenter.default.post(name: Self.statusDidChange, object: self)
    }
    private let defaults: UserDefaults
    public weak var controller: UpdateControlling? {
        didSet { controller?.setAutomaticUpdatesEnabled(isEnabled) }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: ["automaticUpdatesEnabled": true])
    }

    public var isEnabled: Bool {
        get { defaults.bool(forKey: "automaticUpdatesEnabled") }
        set {
            defaults.set(newValue, forKey: "automaticUpdatesEnabled")
            controller?.setAutomaticUpdatesEnabled(newValue)
            notifyStatusChange()
        }
    }

    public func installNow() {
        guard isEnabled, isReady else { return }
        controller?.installNow()
    }

    public func checkForUpdates() {
        guard isEnabled else { return }
        controller?.checkForUpdates()
    }
}

@MainActor public final class UpdateInstallationPolicy {
    private let now: () -> TimeInterval
    private let idleTime: () -> TimeInterval
    private let hasOpenWindows: () -> Bool
    private var readyAt: TimeInterval?
    public private(set) var immediateInstallRequested = false
    public var isEnabled = true

    public init(now: @escaping () -> TimeInterval, idleTime: @escaping () -> TimeInterval,
                hasOpenWindows: @escaping () -> Bool) {
        self.now = now
        self.idleTime = idleTime
        self.hasOpenWindows = hasOpenWindows
    }

    public func updateReady() { readyAt = now() }
    public func requestImmediateInstall() {
        guard readyAt != nil else { return }
        immediateInstallRequested = true
    }
    public func reset() { readyAt = nil; immediateInstallRequested = false }

    public var canInstallNow: Bool {
        guard isEnabled, let readyAt, now() >= readyAt else { return false }
        if immediateInstallRequested { return true }
        let idle = idleTime()
        return idle.isFinite && idle >= 120 && !hasOpenWindows()
    }

    public var canInstallOnQuit: Bool { isEnabled && readyAt != nil }
}

