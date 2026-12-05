import AppKit
import Sparkle
import HomyakUpdateProtocol
import OSLog

@MainActor final class UpdaterAgent: NSObject, NSApplicationDelegate, SPUUpdaterDelegate {
    private var handshake = UpdateHelperHandshake()
    private var session: UUID { handshake.session }
    private let host: Bundle
    private var cancelling = false
    private var replacement: Process?
    private var replacementSession: UUID?
    private var replacementStarted: TimeInterval?
    private let driver = SilentDriver()
    private var updater: SPUUpdater!
    private var prepared = false
    private var watchdog: Timer?
    private var lastPing = ProcessInfo.processInfo.systemUptime
    private var startedAt = ProcessInfo.processInfo.systemUptime
    private var stopping = false
    private var installing = false
    private var installationBegan = false
    private var installationFailed = false
    private var manualRetry = false
    private var hostRequestedQuit = false
    private var expectedVersion: String?
    private var terminalInstallationResult: Bool?
    private lazy var result = UpdateInstallationResult(launch: { [weak self] failed, completion in
        guard let self else { completion(false); return }
        if failed { self.report(.installationFailed) }
        self.launchHost(useAgent: true, failed: failed, completion: completion)
    }, exit: { [weak self] in self?.finish() })
    private var recovery: LaunchAgentRecovery?
    private var loginRecovery: LoginAgentRecovery?
    private var maintenanceExitCode: Int32 = 1
    private lazy var loginRestart = UpdateInstallationResult(launch: { [weak self] _, completion in
        guard let self else { completion(false); return }
        self.recoverLoginHost(completion: completion)
    }, exit: { [weak self] in self?.finish() })
    private var cancellationFoundNoInstaller = false
    private let logger = Logger(subsystem: "local.pult.updater", category: "updates")

    init(host: Bundle) {
        self.host = host
        super.init()
        driver.owner = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(receive(_:)),
            name: UpdateChannel.commandName, object: nil, suspensionBehavior: .deliverImmediately)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(receiveReplacement(_:)),
            name: UpdateChannel.stateName, object: nil, suspensionBehavior: .deliverImmediately)
        logger.notice("Waiting for update handshake")
        watchdog = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.handshake.expired {
                    self.logger.notice("Update handshake timed out")
                    self.finish()
                } else { self.report(.hello) }
            }
        }
        report(.hello)
    }

    private func start(_ mode: UpdateCommand) {
        watchdog?.invalidate()
        if mode == .relaunch {
            let deadline = ProcessInfo.processInfo.systemUptime + 45
            var hostExited = false
            watchdog = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if !self.hostIsRunning { hostExited = true }
                    if hostExited {
                        self.watchdog?.invalidate()
                        self.refreshLoginRegistration()
                    }
                    else if ProcessInfo.processInfo.systemUptime >= deadline { self.finish() }
                }
            }
            report(.relaunching)
            return
        }
        cancelling = mode == .cancel
        startedAt = ProcessInfo.processInfo.systemUptime
        lastPing = startedAt
        updater = SPUUpdater(hostBundle: host, applicationBundle: host, userDriver: driver, delegate: self)
        updater.automaticallyChecksForUpdates = !cancelling
        updater.automaticallyDownloadsUpdates = !cancelling
        updater.updateCheckInterval = 21600
        do {
            try updater.start()
        } catch {
            if cancelling { failCancellation() }
            else { report(.error); NSApp.terminate(nil) }
            return
        }
        watchdog = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let replacementStarted = self.replacementStarted {
                    if ProcessInfo.processInfo.systemUptime - replacementStarted >= 10 { self.failCancellation() }
                    return
                }
                self.report(.hello)
                if self.cancelling && ProcessInfo.processInfo.systemUptime - self.startedAt > 30 {
                    self.failCancellation()
                    return
                }
                self.report(.alive)
                if let terminal = self.terminalInstallationResult { self.result.complete(installedExpectedVersion: terminal, relaunch: !self.hostRequestedQuit) }
                else if self.installationFailed || (self.installationBegan && self.installedExpectedVersion) { self.completeInstallation() }
                if !self.cancelling && !self.installing && ProcessInfo.processInfo.systemUptime - self.lastPing > 30 { self.stop() }
            }
        }
        if cancelling {
            report(.cancelling)
            waitForPreviousProcess()
        } else {
            report(.started)
            if UserDefaults.standard.bool(forKey: "pendingInstallationFailure") { report(.installationFailed) }
        }
    }

    private func refreshLoginRegistration() {
        runLoginMaintenance(argument: "--login-maintenance") { code in
            if code == 1 { self.logger.error("Login registration maintenance failed") }
            self.maintenanceExitCode = code
            self.loginRestart.complete(installedExpectedVersion: true)
        }
    }

    private func runLoginMaintenance(argument: String, completion: @escaping (Int32) -> Void) {
        let executable = host.bundleURL.appendingPathComponent("Contents/MacOS/Pult")
        Task {
            let code = await Task.detached { () -> Int32 in
                let process = Process()
                process.executableURL = executable
                process.arguments = [argument]
                var environment = ProcessInfo.processInfo.environment
                environment.removeValue(forKey: "PULT_LAUNCH_AGENT")
                process.environment = environment
                let ended = DispatchSemaphore(value: 0)
                process.terminationHandler = { _ in ended.signal() }
                do { try process.run() } catch { return 1 }
                guard ended.wait(timeout: .now() + 25) == .success else {
                    if process.isRunning { process.terminate() }
                    return 1
                }
                return process.terminationStatus
            }.value
            completion(code)
        }
    }

    private func recoverLoginHost(completion: @escaping (Bool) -> Void) {
        let recovery = LoginAgentRecovery(wait: { timeout, completion in
            self.waitForHost(deadline: ProcessInfo.processInfo.systemUptime + timeout, completion: completion)
        }, refresh: { completion in
            self.runLoginMaintenance(argument: "--login-refresh", completion: completion)
        }, open: { completion in
            self.openHost(failed: false, completion: completion)
        })
        loginRecovery = recovery
        recovery.start(maintenanceExitCode: maintenanceExitCode, completion: completion)
    }

    private func launchHost(useAgent: Bool, failed: Bool, completion: @escaping (Bool) -> Void) {
        let recovery = LaunchAgentRecovery(kick: { completion in
            let hostURL = self.host.bundleURL
            Task {
                let result = await Task.detached { LaunchAgentRestart.kickstart(host: hostURL) }.value
                completion(result)
            }
        }, wait: { timeout, completion in
            self.waitForHost(deadline: ProcessInfo.processInfo.systemUptime + timeout, completion: completion)
        }, open: { completion in
            self.openHost(failed: failed, completion: completion)
        })
        self.recovery = recovery
        recovery.start(useAgent: useAgent, completion: completion)
    }

    private func waitForHost(deadline: TimeInterval, completion: @escaping (Bool) -> Void) {
        if hostIsRunning { completion(true) }
        else if ProcessInfo.processInfo.systemUptime >= deadline { completion(false) }
        else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.waitForHost(deadline: deadline, completion: completion) } }
    }

    private func openHost(failed: Bool, completion: @escaping (Bool) -> Void) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.arguments = failed ? ["--update-failed"] : []
        var completed = false
        let finish: (Bool) -> Void = { running in
            guard !completed else { return }
            completed = true
            completion(running)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { finish(false) }
        NSWorkspace.shared.openApplication(at: host.bundleURL, configuration: configuration) { application, error in
            DispatchQueue.main.async { finish(application != nil && error == nil && application?.isTerminated == false) }
        }
    }

    private func waitForPreviousProcess() {
        let previousRunning = NSRunningApplication.runningApplications(withBundleIdentifier: "local.pult.updater").contains {
            $0.processIdentifier != getpid() && !$0.isTerminated && $0.bundleURL?.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
        }
        if previousRunning {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.waitForPreviousProcess() }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.updater.checkForUpdates() }
        }
    }

    @objc private func receive(_ notification: Notification) {
        guard notification.userInfo == nil,
              let command = UpdateChannel.command(notification.object, session: session) else { return }
        if handshake.mode == nil {
            if handshake.receive(command) { start(command) }
            return
        }
        if handshake.mode == .relaunch {
            if command == .relaunch { report(.relaunching) }
            else if handshake.cancelsRelaunch(command) { finish() }
            return
        }
        switch command {
        case .relaunch: break
        case .start, .cancel:
            if command == handshake.mode { report(cancelling ? .cancelling : .started) }
        case .ping: lastPing = ProcessInfo.processInfo.systemUptime; report(.alive)
        case .check:
            guard !cancelling, !stopping, updater.canCheckForUpdates else { return }
            UserDefaults.standard.removeObject(forKey: "pendingInstallationFailure")
            manualRetry = true
            updater.checkForUpdatesInBackground()
        case .install:
            guard !cancelling, !stopping, !installationFailed, prepared else { return }
            installing = true
            report(.installationRequested)
        case .stop: stop()
        case .quit:
            if !cancelling {
                hostRequestedQuit = true
                if prepared || installing { installing = true }
                else { finish() }
            }
        }
    }

    @objc private func receiveReplacement(_ notification: Notification) {
        guard stopping, replacement?.isRunning == true, notification.userInfo == nil else { return }
        if let newSession = UpdateChannel.helloSession(notification.object), newSession != session {
            if replacementSession == nil { replacementSession = newSession }
            guard replacementSession == newSession else { return }
            DistributedNotificationCenter.default().postNotificationName(UpdateChannel.commandName,
                object: UpdateChannel.encode(UpdateCommand.cancel.rawValue, session: newSession), userInfo: nil, deliverImmediately: true)
        } else if let replacementSession,
                  UpdateChannel.state(notification.object, session: replacementSession) == .cancelling {
            finish()
        }
    }

    func stop() {
        guard !cancelling, !stopping else { return }
        stopping = true
        replacementStarted = ProcessInfo.processInfo.systemUptime
        let process = Process()
        process.executableURL = Bundle.main.executableURL
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            replacement = process
        } catch {
            failCancellation()
        }
    }

    private func failCancellation() {
        report(.cancellationFailed)
        NSApp.terminate(nil)
    }

    func cancellationCheckStarted() { cancellationFoundNoInstaller = true }

    func report(_ state: UpdateState) {
        if state != .alive && state != .hello { logger.notice("Update state: \(state.rawValue, privacy: .public)") }
        DistributedNotificationCenter.default().postNotificationName(UpdateChannel.stateName,
            object: UpdateChannel.encode(state.rawValue, session: session), userInfo: nil, deliverImmediately: true)
    }

    func finish() {
        report(.stopped)
        NSApp.terminate(nil)
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        if cancelling {
            guard updateCheck == .updates else { throw AgentError.cancelled }
            return
        }
        let retry = manualRetry
        manualRetry = false
        if installationBegan || installationFailed {
            completeInstallation()
            guard terminalInstallationResult == nil, hostIsRunning, retry else { throw AgentError.cancelled }
        }
        guard !stopping, updateCheck == .updatesInBackground else {
            report(.permissionRequired)
            throw AgentError.interactionRequired
        }
        guard FileManager.default.isWritableFile(atPath: host.bundlePath),
              FileManager.default.isWritableFile(atPath: host.bundleURL.deletingLastPathComponent().path) else {
            report(.permissionRequired)
            throw AgentError.interactionRequired
        }
        prepared = false
        installing = false
        installationBegan = false
        installationFailed = false
        expectedVersion = nil
        terminalInstallationResult = nil
        report(.checking)
    }

    func feedURLString(for updater: SPUUpdater) -> String? {
        cancelling ? Bundle.main.url(forResource: "cancel-appcast", withExtension: "xml")?.absoluteString : host.object(forInfoDictionaryKey: "SUFeedURL") as? String
    }

    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
        guard !cancelling, !stopping, item.installationType == "application", !item.isInformationOnlyUpdate,
              !item.isMajorUpgrade else { throw AgentError.interactionRequired }
    }

    func updater(_ updater: SPUUpdater, shouldDownloadReleaseNotesForUpdate item: SUAppcastItem) -> Bool { false }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock: @escaping () -> Void) -> Bool {
        expectedVersion = item.versionString
        prepared = true
        report(.ready)
        return true
    }

    private var installedExpectedVersion: Bool {
        guard let expectedVersion,
              let data = try? Data(contentsOf: host.bundleURL.appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return false }
        return info["CFBundleVersion"] as? String == expectedVersion
    }

    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        expectedVersion = item.versionString
        installationBegan = true
        installing = true
    }

    private var hostIsRunning: Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: "local.pult").contains {
            $0.bundleURL?.standardizedFileURL == host.bundleURL.standardizedFileURL && !$0.isTerminated
        }
    }

    private func completeInstallation() {
        let installed = installedExpectedVersion
        guard UpdateInstallationResult.canResolve(installedExpectedVersion: installed, hostIsRunning: hostIsRunning,
            installationRequested: prepared || installing || installationBegan, failed: installationFailed) else { return }
        terminalInstallationResult = installed
        UserDefaults.standard.set(!installed, forKey: "pendingInstallationFailure")
        result.complete(installedExpectedVersion: installed, relaunch: !hostRequestedQuit)
    }

    private func failInstallation() {
        if !installationFailed { report(.error) }
        installationFailed = true
        completeInstallation()
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        if prepared || installing || installationBegan { failInstallation() }
    }

    func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool { false }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        if cancelling {
            if cancellationFoundNoInstaller { finish() }
            else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.updater.checkForUpdates() } }
            return
        }
        if error != nil && (prepared || installing || installationBegan) { failInstallation() }
        if installationBegan || installationFailed {
            if installedExpectedVersion { completeInstallation() }
            else { failInstallation() }
            return
        }
        prepared = false
        installing = false
        if error is AgentError { return }
        if let error = error as NSError? {
            if error.domain == SUSparkleErrorDomain && error.code == SUError.noUpdateError.rawValue { report(.upToDate) }
            else { report(.error) }
        }
    }

    enum AgentError: Error { case cancelled, interactionRequired }
}

@MainActor final class SilentDriver: NSObject, SPUUserDriver {
    weak var owner: UpdaterAgent?
    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: false, sendSystemProfile: false))
    }
    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) { owner?.cancellationCheckStarted(); cancellation() }
    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        reply(state.stage == .installing ? .skip : .dismiss)
    }
    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}
    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) { acknowledgement() }
    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) { acknowledgement() }
    func showDownloadInitiated(cancellation: @escaping () -> Void) { cancellation() }
    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {}
    func showDownloadDidReceiveData(ofLength length: UInt64) {}
    func showDownloadDidStartExtractingUpdate() {}
    func showExtractionReceivedProgress(_ progress: Double) {}
    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) { reply(.skip) }
    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {}
    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) { acknowledgement() }
    func dismissUpdateInstallation() {}
}

MainActor.assumeIsolated {
guard Bundle.main.bundleIdentifier == "local.pult.updater",
      let host = Bundle(url: Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()),
      host.bundleIdentifier == "local.pult" else { exit(2) }
let application = NSApplication.shared
application.setActivationPolicy(.prohibited)
let agent = UpdaterAgent(host: host)
application.delegate = agent
application.run()

}
