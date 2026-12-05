import AppKit
import BrathProtocol

@MainActor public final class BrathPreferences {
    public static let shared = BrathPreferences()
    public static let didChange = Notification.Name("local.pult.brath.enabledChanged")
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var isEnabled: Bool {
        get { defaults.object(forKey: "brathEnabled") == nil || defaults.bool(forKey: "brathEnabled") }
        set {
            guard newValue != isEnabled || defaults.object(forKey: "brathEnabled") == nil else { return }
            defaults.set(newValue, forKey: "brathEnabled")
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
    }
}

@MainActor public protocol BrathHelperLaunching: AnyObject {
    var didTerminate: (() -> Void)? { get set }
    func launch(completion: @escaping (Bool) -> Void)
}

@MainActor private final class WorkspaceBrathHelper: BrathHelperLaunching {
    var didTerminate: (() -> Void)?
    private var application: NSRunningApplication?
    private var observer: NSObjectProtocol?
    private let url: URL

    init(url: URL) {
        self.url = url
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self, let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.processIdentifier == self.application?.processIdentifier else { return }
                self.application = nil
                self.didTerminate?()
            }
        }
    }

    deinit {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }

    func launch(completion: @escaping (Bool) -> Void) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { [weak self] application, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.application = application
                completion(application != nil && application?.isTerminated == false && error == nil)
            }
        }
    }
}

@MainActor private final class ClosureBrathHelper: BrathHelperLaunching {
    var didTerminate: (() -> Void)?
    private let open: () -> Void

    init(_ open: @escaping () -> Void) { self.open = open }

    func launch(completion: @escaping (Bool) -> Void) {
        open()
        completion(true)
    }
}

@MainActor public final class BrathLauncher {
    private var enabled: Bool
    private var started = false
    private var launching = false
    private var running = false
    private var stopping = false
    private var launchHolds = 0
    private var restartPending = false
    private var restarts: [TimeInterval] = []
    private let now: () -> TimeInterval
    private let helper: BrathHelperLaunching
    private let quit: () -> Void

    public init(enabled: Bool, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                launch: (() -> Void)? = nil, quit: (() -> Void)? = nil, helper: BrathHelperLaunching? = nil,
                bundle: Bundle = .main) {
        self.enabled = enabled
        self.now = now
        if let helper { self.helper = helper }
        else if let launch { self.helper = ClosureBrathHelper(launch) }
        else { self.helper = WorkspaceBrathHelper(url: bundle.bundleURL.appendingPathComponent("Contents/Helpers/Brath.app")) }
        let sender = BrathEventSender()
        self.quit = quit ?? { sender.send(.quit) }
        self.helper.didTerminate = { [weak self] in self?.helperTerminated() }
    }

    public func start() {
        guard enabled, !started else { return }
        started = true
        open()
    }

    public func stop() {
        started = false
        restartPending = false
        stopping = launching || running
        quit()
    }

    public func setEnabled(_ enabled: Bool) {
        guard self.enabled != enabled else { return }
        self.enabled = enabled
        if enabled { start() } else { stop() }
    }

    public func helperTerminated() {
        running = false
        let wasStopping = stopping
        stopping = false
        guard enabled, started else { return }
        restartPending = !wasStopping
        open()
    }

    public func holdLaunches() {
        launchHolds += 1
    }

    public func releaseLaunches() {
        guard launchHolds > 0 else { return }
        launchHolds -= 1
        open()
    }

    private func open() {
        guard enabled, started, launchHolds == 0, !launching, !running, !stopping else { return }
        if restartPending {
            let time = now()
            restarts.removeAll { time - $0 >= 3600 }
            guard restarts.count < 3 else { return }
            restarts.append(time)
            restartPending = false
        }
        launching = true
        helper.launch { [weak self] success in
            guard let self else { return }
            self.launching = false
            self.running = success
            if !success { self.helperTerminated(); return }
            if !self.enabled || !self.started || self.stopping {
                self.stopping = true
                self.quit()
            }
        }
    }
}
