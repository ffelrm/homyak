import AppKit
import HomyakCore
import HomyakUpdateProtocol

@MainActor public protocol UpdateHelperLaunching: AnyObject {
    var isRunning: Bool { get }
    func launch(at url: URL, completion: @escaping (Bool) -> Void)
    func send(_ command: UpdateCommand, session: UUID)
}

@MainActor private final class WorkspaceUpdateHelper: UpdateHelperLaunching {
    private var application: NSRunningApplication?
    private var url: URL?
    var isRunning: Bool {
        if application?.isTerminated == false { return true }
        return NSRunningApplication.runningApplications(withBundleIdentifier: "local.pult.updater").contains {
            $0.bundleURL?.standardizedFileURL == url?.standardizedFileURL && !$0.isTerminated
        }
    }

    func launch(at url: URL, completion: @escaping (Bool) -> Void) {
        self.url = url
        waitForPrevious(at: url, deadline: ProcessInfo.processInfo.systemUptime + 40, completion: completion)
    }

    private func waitForPrevious(at url: URL, deadline: TimeInterval, completion: @escaping (Bool) -> Void) {
        if isRunning {
            guard ProcessInfo.processInfo.systemUptime < deadline else { completion(false); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                self.waitForPrevious(at: url, deadline: deadline, completion: completion)
            }
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { application, error in
            DispatchQueue.main.async {
                self.application = application
                completion(application != nil && error == nil)
            }
        }
    }

    func send(_ command: UpdateCommand, session: UUID) {
        DistributedNotificationCenter.default().postNotificationName(UpdateChannel.commandName,
            object: UpdateChannel.encode(command.rawValue, session: session), userInfo: nil, deliverImmediately: true)
    }
}

@MainActor public final class UpdateController: NSObject, UpdateControlling {
    private let preferences: UpdatePreferences
    public let policy: UpdateInstallationPolicy
    private let launcher: UpdateHelperLaunching
    private let helperURL: URL
    private let now: () -> TimeInterval
    private let requestTermination: () -> Void
    private var lastResponse: TimeInterval = 0
    private var session: UUID?
    private var rejectedSession: UUID?
    private var awaitingSession = false
    private var handshakeAcknowledged = false
    private var handshakeStarted: TimeInterval?
    private var cancellationOnly = false
    private var timer: Timer?
    private var ready = false {
        didSet {
            preferences.isReady = ready
            if !ready { immediateTerminationRequested = false }
        }
    }
    private let canInstallImmediately: () -> Bool
    private var immediateTerminationRequested = false
    private var pendingCheck = false
    private var stopping = false
    private var cancellationStarted: TimeInterval?
    private var lostHelper = false
    private var loginHandoff: ((Bool) -> Void)?
    private var relaunchOnly = false
    private var launchHandoffConfirmed = false
    private var recoverAfterHandoff = false
    private var launching = false
    private var terminationPending = false
    private var exitingForUpdate = false
    private var updateTerminationRequested = false
    private var restoredFailure: Bool
    public private(set) var isStarted = false
    public var helperRunning: Bool { launcher.isRunning }

    public static func hasOpenWindows(_ windows: [NSWindow], statusItemWindow: NSWindow? = nil) -> Bool {
        windows.contains { $0 !== statusItemWindow && ($0.isVisible || $0.isMiniaturized || $0.attachedSheet != nil || $0.sheetParent != nil) }
    }

    public init(preferences: UpdatePreferences, bundle: Bundle = .main,
                launcher: UpdateHelperLaunching? = nil,
                restoredFailure: Bool = CommandLine.arguments.contains("--update-failed"),
                requestTermination: @escaping () -> Void = { NSApp.terminate(nil) },
                now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                idleTime: @escaping () -> TimeInterval = {
                    CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .init(rawValue: UInt32.max)!)
                }, canInstallImmediately: @escaping () -> Bool = { true }, hasOpenWindows: @escaping () -> Bool) {
        self.now = now
        self.requestTermination = requestTermination
        self.canInstallImmediately = canInstallImmediately
        self.preferences = preferences
        self.launcher = launcher ?? WorkspaceUpdateHelper()
        self.restoredFailure = restoredFailure
        helperURL = bundle.bundleURL.appendingPathComponent("Contents/Helpers/HomyakUpdater.app")
        policy = UpdateInstallationPolicy(now: now, idleTime: {
            if UpdateTestMode.idleOverride(info: bundle.infoDictionary ?? [:], requested: UserDefaults.standard.bool(forKey: "PULTTestAssumeIdle")) { return 120 }
            return idleTime()
        }, hasOpenWindows: hasOpenWindows)
        super.init()
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(receiveNotification(_:)),
            name: UpdateChannel.stateName, object: nil, suspensionBehavior: .deliverImmediately)
        preferences.controller = self
    }

    deinit { DistributedNotificationCenter.default().removeObserver(self) }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        setAutomaticUpdatesEnabled(preferences.isEnabled)
        if restoredFailure { preferences.status = UpdateInstallationResult.failureMessage }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func launch(cancellationOnly: Bool) {
        guard !launching else { return }
        launching = true
        rejectedSession = session
        session = nil
        handshakeAcknowledged = false
        awaitingSession = false
        self.cancellationOnly = cancellationOnly
        lastResponse = now()
        launcher.launch(at: helperURL) { [weak self] success in
            guard let self else { return }
            self.launching = false
            if !success { self.receive(cancellationOnly ? .cancellationFailed : .error) }
            else {
                self.lostHelper = true
                self.beginHandshake(cancellationOnly: self.cancellationOnly || !self.preferences.isEnabled)
            }
        }
    }

    private func send(_ command: UpdateCommand) {
        guard let session else { return }
        launcher.send(command, session: session)
    }

    private func beginHandshake(cancellationOnly: Bool) {
        rejectedSession = session ?? rejectedSession
        session = nil
        awaitingSession = true
        handshakeAcknowledged = false
        handshakeStarted = now()
        self.cancellationOnly = cancellationOnly
    }

    public func receiveHello(_ newSession: UUID) {
        guard isStarted, !terminationPending else { return }
        if awaitingSession {
            guard newSession != rejectedSession else { return }
            session = newSession
            awaitingSession = false
        }
        guard session == newSession, !handshakeAcknowledged else { return }
        send(relaunchOnly ? .relaunch : (cancellationOnly || !preferences.isEnabled ? .cancel : .start))
    }

    public func setAutomaticUpdatesEnabled(_ enabled: Bool) {
        policy.isEnabled = enabled
        guard isStarted else { return }
        if enabled {
            guard !helperRunning, !stopping else { return }
            launch(cancellationOnly: false)
        } else {
            preferences.status = "Автообновление выключено"
            policy.reset()
            ready = false
            pendingCheck = false
            guard !stopping, helperRunning || lostHelper || launching else { return }
            stopping = true
            cancellationStarted = now()
            if session != nil && helperRunning {
                if handshakeAcknowledged {
                    send(.stop)
                    beginHandshake(cancellationOnly: true)
                } else {
                    cancellationOnly = true
                    send(.cancel)
                }
            } else if launching || awaitingSession {
                cancellationOnly = true
            } else { launch(cancellationOnly: true) }
        }
    }

    public func prepareForLaunchChange(_ completion: @escaping (Bool) -> Void) {
        guard loginHandoff == nil, !terminationPending else { completion(false); return }
        loginHandoff = completion
        setAutomaticUpdatesEnabled(false)
        if !helperRunning && !launching && !stopping {
            relaunchOnly = true
            launch(cancellationOnly: false)
        }
    }

    public func cancelLaunchChange() {
        send(.stop)
        launchHandoffConfirmed = false
        relaunchOnly = false
        stopping = true
        cancellationStarted = now()
        policy.isEnabled = preferences.isEnabled
    }

    public func checkForUpdates() {
        guard preferences.isEnabled else { return }
        restoredFailure = false
        pendingCheck = true
        if helperRunning && handshakeAcknowledged { send(.check) }
        else { setAutomaticUpdatesEnabled(true) }
    }

    public func installNow() {
        guard preferences.isEnabled, ready, helperRunning, handshakeAcknowledged,
              !stopping, !terminationPending, !immediateTerminationRequested, canInstallImmediately() else { return }
        policy.requestImmediateInstall()
        send(.install)
    }

    public func tick() {
        preferences.canInstallImmediately = canInstallImmediately()
        guard !terminationPending else { return }
        if launching { return }
        if recoverAfterHandoff && !helperRunning {
            recoverAfterHandoff = false
            stopping = false
            launch(cancellationOnly: !preferences.isEnabled)
            return
        }
        if let handshakeStarted, !handshakeAcknowledged {
            if now() - handshakeStarted >= 10 {
                awaitingSession = false
                self.handshakeStarted = nil
                send(.stop)
                session = nil
                receive(cancellationOnly ? .cancellationFailed : .error)
            }
            return
        }
        if stopping {
            if !helperRunning {
                stopping = false
                cancellationStarted = nil
                lostHelper = false
                if loginHandoff != nil {
                    relaunchOnly = true
                    launch(cancellationOnly: false)
                } else if preferences.isEnabled { launch(cancellationOnly: false) }
            } else if let cancellationStarted, now() - cancellationStarted > 30 {
                receive(.cancellationFailed)
            }
            return
        }
        guard helperRunning else {
            if ready { lostHelper = true; ready = false; policy.reset(); receive(.error) }
            return
        }
        if now() - lastResponse > 30 { lostHelper = true; receive(.error) }
        send(.ping)
        if ready && policy.canInstallNow && (!policy.immediateInstallRequested || canInstallImmediately()) { send(.install) }
    }

    @objc private func receiveNotification(_ notification: Notification) {
        guard notification.userInfo == nil else { return }
        if let hello = UpdateChannel.helloSession(notification.object) { receiveHello(hello); return }
        guard let session, let state = UpdateChannel.state(notification.object, session: session) else { return }
        receive(state)
    }

    public func receive(_ state: UpdateState) {
        lastResponse = now()
        switch state {
        case .hello: break
        case .relaunching:
            guard relaunchOnly, loginHandoff != nil else { return }
            launchHandoffConfirmed = true
            handshakeAcknowledged = true
            handshakeStarted = nil
            let callback = loginHandoff
            loginHandoff = nil
            callback?(true)
        case .cancelling:
            handshakeAcknowledged = true
            handshakeStarted = nil
        case .alive: break
        case .started:
            handshakeAcknowledged = true
            handshakeStarted = nil
            if !preferences.isEnabled || cancellationOnly {
                send(.stop)
                beginHandshake(cancellationOnly: true)
                return
            }
            if !restoredFailure { preferences.status = "Автообновление включено" }
            if pendingCheck { send(.check); pendingCheck = false }
        case .ready:
            guard preferences.isEnabled, !stopping else { return }
            ready = true
            policy.updateReady()
            preferences.status = "Обновление готово; установится во время простоя или при выходе"
            tick()
        case .installationRequested:
            guard !terminationPending, ready, !stopping, policy.canInstallNow else { return }
            if policy.immediateInstallRequested {
                guard !immediateTerminationRequested, canInstallImmediately(), helperRunning else { return }
                immediateTerminationRequested = true
            }
            updateTerminationRequested = true
            defer { updateTerminationRequested = false }
            requestTermination()
        case .checking: if !restoredFailure { preferences.status = "Проверяем обновления…" }
        case .upToDate:
            ready = false
            policy.reset()
            if !restoredFailure { preferences.status = "Установлена последняя версия" }
        case .error:
            failLoginHandoff()
            ready = false
            policy.reset()
            if !restoredFailure { preferences.status = "Обновления недоступны; можно повторить проверку позже" }
        case .permissionRequired: preferences.status = "Обновите Хомяка командой установки из README"
        case .installationFailed:
            restoredFailure = true
            preferences.status = UpdateInstallationResult.failureMessage
        case .cancellationFailed:
            failLoginHandoff()
            lostHelper = true
            stopping = false
            cancellationStarted = nil
            preferences.status = "Отмена не подтверждена; подготовленное обновление может установиться при выходе"
        case .stopped: break
        }
    }

    private func failLoginHandoff() {
        let callback = loginHandoff
        loginHandoff = nil
        relaunchOnly = false
        policy.isEnabled = preferences.isEnabled
        callback?(false)
        if callback != nil && preferences.isEnabled { recoverAfterHandoff = true }
    }

    public func prepareToTerminate() -> NSApplication.TerminateReply {
        guard !terminationPending else { return .terminateLater }
        let updateRequest = updateTerminationRequested
        updateTerminationRequested = false
        if updateRequest {
            guard ready, !stopping, policy.canInstallNow,
                  !policy.immediateInstallRequested || canInstallImmediately() else {
                immediateTerminationRequested = false
                exitingForUpdate = false
                return .terminateCancel
            }
            exitingForUpdate = true
        } else { exitingForUpdate = false }
        return .terminateNow
    }

    public func prepareToTerminate(shutdown: HistoryShutdown, reply: @escaping () -> Void) -> NSApplication.TerminateReply {
        let decision = prepareToTerminate()
        guard decision == .terminateNow else { return decision }
        terminationPending = true
        timer?.invalidate()
        timer = nil
        shutdown.drain(completion: reply)
        return .terminateLater
    }

    public func applicationWillTerminate() {
        timer?.invalidate()
        timer = nil
        if !exitingForUpdate && !launchHandoffConfirmed && helperRunning { send(preferences.isEnabled ? .quit : .stop) }
    }
}
