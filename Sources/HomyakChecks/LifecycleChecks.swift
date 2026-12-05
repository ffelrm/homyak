import AppKit
import ServiceManagement
import HomyakCore
import HomyakUpdateProtocol
import HomyakUpdates

@MainActor private final class LoginServiceSpy: LoginLaunchService {
    var status: SMAppService.Status = .notRegistered
    var onRegister: () -> Void = {}
    var onUnregister: () -> Void = {}
    var failRegister = false
    var failUnregister = false
    var deferUnregister = false
    var finishUnregister: (() -> Void)?
    func unregisterForRefresh(_ completion: @escaping (Error?) -> Void) {
        guard !failUnregister else { completion(NSError(domain: "LoginServiceSpy", code: 2)); return }
        let finish = { self.unregister(); completion(nil) }
        if deferUnregister { finishUnregister = finish } else { finish() }
    }
    func register() throws {
        if failRegister { onRegister(); throw NSError(domain: "LoginServiceSpy", code: 1) }
        status = .enabled
        onRegister()
    }
    func unregister() { onUnregister(); status = .notRegistered }
}

@MainActor func lifecycleChecks() throws {
    try modalShutdownChecks()
    try loginRevisionChecks()
    try loginRegistrationRaceChecks()
    try loginRecoveryChecks()
    try loginAgentRefreshChecks()
    loginAgentRecoveryChecks()
    try installScriptChecks()
    let suite = "local.pult.checks.login.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let agent = LoginServiceSpy()
    let legacy = LoginServiceSpy()
    var events: [String] = []
    agent.onRegister = { events.append("register") }
    legacy.onUnregister = { events.append("unregister legacy") }
    legacy.status = .enabled
    let login = LoginLaunchController(defaults: defaults, agent: agent, legacy: legacy)
    login.bootstrap()
    expectEqual(events, ["unregister legacy", "register"])
    check(login.isEnabled)
    login.bootstrap()
    expectEqual(events.count, 2)
    var prepared: ((Bool) -> Void)?
    var restarted = false
    login.prepareForChange = { prepared = $0 }
    login.afterChange = { restarted = true }
    login.setEnabled(false)
    check(login.isEnabled, "unregister waits for helper and history drain")
    prepared?(false)
    check(login.isEnabled && !restarted, "failed handoff cannot kill the app")
    login.setEnabled(false)
    prepared?(true)
    check(login.isEnabled && restarted, "parent exits before unregister can kill its agent process")
    LoginLaunchController(defaults: defaults, agent: agent, legacy: legacy, isManagedProcess: false).performPendingChange { check($0) }
    check(!login.isEnabled)
    LoginLaunchController(defaults: defaults, agent: agent, legacy: legacy).bootstrap()
    check(!login.isEnabled, "explicit opt-out survives next launch")
    defaults.removeObject(forKey: "loginLaunchAgentMigrated")
    LoginLaunchController(defaults: defaults, agent: agent, legacy: legacy).bootstrap()
    check(!login.isEnabled, "explicit opt-out is respected during migration")
    login.setEnabled(true)
    check(!login.isEnabled, "enabling waits for managed handoff")
    prepared?(true)
    LoginLaunchController(defaults: defaults, agent: agent, legacy: legacy, isManagedProcess: false).performPendingChange { check($0) }
    check(login.isEnabled)
    agent.status = .requiresApproval
    check(login.statusText.contains("Объекты входа"))
    agent.status = .notRegistered
    defaults.removeObject(forKey: "loginLaunchAwaitingManagedProcess")
    login.bootstrap()
    check(!login.isEnabled, "bootstrap is evaluated once per process")

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let lock = folder.appendingPathComponent("process.lock")
    var first: SingleInstanceLease? = try require(SingleInstanceLease.acquire(at: lock))
    check(first != nil)
    let second = try SingleInstanceLease.acquire(at: lock)
    var activations = 0
    expectEqual(AppExitPolicy.duplicate(acquired: second != nil) { activations += 1 }, 0)
    expectEqual(activations, 1)
    first = nil
    let next = try require(SingleInstanceLease.acquire(at: lock))
    withExtendedLifetime(next) {
        check(AppExitPolicy.duplicate(acquired: true) { activations += 1 } == nil)
    }
    expectEqual(AppExitPolicy.normal, 0)
    expectEqual(AppExitPolicy.installation, 0)
    expectEqual(activations, 1)

    let production: [String: Any] = ["SUFeedURL": "https://github.com/ffelrm/homyak/releases/latest/download/appcast.xml"]
    check(!UpdateTestMode.idleOverride(info: production, requested: true))
    check(!UpdateTestMode.idleOverride(info: ["SUFeedURL": "http://localhost:8765/appcast.xml"], requested: true))
    var local = production
    local["HOMYAKLocalUpdateTesting"] = true
    check(!UpdateTestMode.idleOverride(info: local, requested: true))
    local["SUFeedURL"] = "http://127.0.0.1:8765/appcast.xml"
    check(UpdateTestMode.idleOverride(info: local, requested: true))
    check(!UpdateTestMode.idleOverride(info: local, requested: false))

    agent.status = .enabled
    defaults.removeObject(forKey: "loginLaunchAwaitingManagedProcess")
    var transfers = 0
    let manual = LoginLaunchController(defaults: defaults, agent: agent, legacy: legacy, isManagedProcess: false)
    manual.prepareForChange = { _ in transfers += 1 }
    manual.bootstrap()
    expectEqual(transfers, 1)
    let managed = LoginLaunchController(defaults: defaults, agent: agent, legacy: legacy, isManagedProcess: true)
    managed.prepareForChange = { _ in transfers += 1 }
    managed.bootstrap()
    expectEqual(transfers, 1)
    defaults.set(Date(), forKey: "loginLaunchAwaitingManagedProcess")
    let fallback = LoginLaunchController(defaults: defaults, agent: agent, legacy: legacy, isManagedProcess: false)
    fallback.prepareForChange = { _ in transfers += 1 }
    fallback.bootstrap()
    expectEqual(transfers, 1)
    check(fallback.statusText.contains("Объекты входа"), "failed kickstart keeps manual instance and explains approval")
    LoginLaunchController(defaults: defaults, agent: agent, legacy: legacy, isManagedProcess: true).bootstrap()
    check(defaults.object(forKey: "loginLaunchAwaitingManagedProcess") == nil)
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let plist = try require(try PropertyListSerialization.propertyList(from: Data(contentsOf: root.appendingPathComponent("Resources/local.pult.agent.plist")), format: nil) as? [String: Any])
    expectEqual(plist["Label"] as? String, "local.pult.agent")
    expectEqual(plist["BundleProgram"] as? String, "Contents/MacOS/Pult")
    expectEqual(plist["KeepAlive"] as? [String: Bool], ["SuccessfulExit": false, "Crashed": true])
    expectEqual(plist["EnvironmentVariables"] as? [String: String], ["PULT_LAUNCH_AGENT": "1"])
    expectEqual(plist["RunAtLoad"] as? Bool, true)
    expectEqual(plist["ThrottleInterval"] as? Int, 10)
    expectEqual(plist["LimitLoadToSessionType"] as? String, "Aqua")
    expectEqual(plist["ProcessType"] as? String, "Interactive")

    let host = URL(fileURLWithPath: "/Applications/Homyak.app")
    var commands: [[String]] = []
    check(LaunchAgentRestart.kickstart(host: host, run: { arguments in
        commands.append(arguments)
        return (0, "\tprogram = /Applications/Homyak.app/Contents/MacOS/Pult\n")
    }) == .started)
    expectEqual(commands.map { $0[0] }, ["print", "kickstart"])
    commands.removeAll()
    check(LaunchAgentRestart.kickstart(host: host, run: { arguments in
        commands.append(arguments)
        return (0, "\tprogram = /Applications/Other.app/Contents/MacOS/Pult\n")
    }) == .notRegistered)
    expectEqual(commands.count, 1)
    check(LaunchAgentRestart.kickstart(host: host, run: { _ in nil }) == .failed)
    check(LaunchAgentRestart.kickstart(host: host, run: { args in
        args[0] == "print" ? (0, "program = /Applications/Homyak.app/Contents/MacOS/Pult") : (1, "denied")
    }) == .failed, "kickstart failure is distinct from an absent agent")
}

@MainActor private func loginAgentRefreshChecks() throws {
    let suite = "local.pult.checks.login-refresh.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let agent = LoginServiceSpy()
    let legacy = LoginServiceSpy()
    let time = Date(timeIntervalSince1970: 2000)
    var events: [String] = []
    agent.onUnregister = { events.append("unregister") }
    agent.onRegister = {
        events.append("register")
        expectEqual(defaults.object(forKey: "loginLaunchAwaitingManagedProcess") as? Date, time)
    }
    let make = { managed in LoginLaunchController(defaults: defaults, agent: agent, legacy: legacy, isManagedProcess: managed, revision: "new", now: { time }) }
    make(true).refreshAgentRegistration { check(!$0) }
    defaults.set(false, forKey: LoginLaunchController.choiceKey)
    make(false).refreshAgentRegistration { check(!$0) }
    check(events.isEmpty && defaults.object(forKey: "loginLaunchAwaitingManagedProcess") == nil, "managed process and explicit opt-out cannot refresh")
    defaults.removeObject(forKey: LoginLaunchController.choiceKey)
    for status in [SMAppService.Status.enabled, .notRegistered, .notFound, .requiresApproval] {
        events.removeAll()
        agent.status = status
        defaults.set("old", forKey: LoginLaunchController.revisionKey)
        defaults.removeObject(forKey: "loginLaunchAwaitingManagedProcess")
        agent.deferUnregister = status == .enabled
        var result: Bool?
        let controller = make(false)
        controller.refreshAgentRegistration { result = $0 }
        if status == .enabled {
            check(events.isEmpty && result == nil, "refresh waits for asynchronous unregister completion")
            agent.finishUnregister?()
        }
        check(result == true && controller.isAgentEnabled)
        expectEqual(events, status == .enabled ? ["unregister", "register"] : ["register"])
        expectEqual(defaults.string(forKey: LoginLaunchController.revisionKey), "new")
    }
    agent.deferUnregister = false
    agent.status = .enabled
    events.removeAll()
    defaults.set("new", forKey: LoginLaunchController.revisionKey)
    var sameRevisionResult: Bool?
    make(false).refreshAgentRegistration { sameRevisionResult = $0 }
    check(sameRevisionResult == true, "refresh succeeds even when the registered revision matches")
    expectEqual(events, ["unregister", "register"])
    agent.failUnregister = true
    events.removeAll()
    var unregisterFailureResult: Bool?
    make(false).refreshAgentRegistration { unregisterFailureResult = $0 }
    check(unregisterFailureResult == false, "unregister failure fails refresh")
    check(events.isEmpty && agent.status == .enabled, "unregister failure prevents register")
    agent.failUnregister = false
    agent.status = .enabled
    agent.failRegister = true
    events.removeAll()
    defaults.set("old", forKey: LoginLaunchController.revisionKey)
    make(false).refreshAgentRegistration { check(!$0) }
    expectEqual(events, ["unregister", "register"])
    expectEqual(defaults.string(forKey: LoginLaunchController.revisionKey), "old")
    agent.failRegister = false
    agent.onRegister = { agent.status = .requiresApproval }
    let approval = make(false)
    var approvalResult: Bool?
    approval.refreshAgentRegistration { succeeded in
        approvalResult = succeeded
        expectEqual(LoginMaintenanceExit.code(succeeded: succeeded, agentEnabled: approval.isAgentEnabled), Int32(2))
    }
    check(approvalResult == true, "successful registration requiring approval is successful maintenance")
    check(approval.isEnabled && !approval.isAgentEnabled, "approval is not an enabled agent")
    for succeeded in [false, true] {
        for enabled in [false, true] {
            expectEqual(LoginMaintenanceExit.code(succeeded: succeeded, agentEnabled: enabled), succeeded ? (enabled ? Int32(0) : 2) : 1)
        }
    }
}

@MainActor private func loginAgentRecoveryChecks() {
    for maintenanceCode: Int32 in [0, 1, 2] {
        for firstRunning in [false, true] {
            for refreshCode: Int32 in [0, 1, 2] {
                for secondRunning in [false, true] {
                    var events: [String] = []
                    var waits: [TimeInterval] = []
                    var pending: ((Bool) -> Void)?
                    var replies: [Bool] = []
                    let recovery = LoginAgentRecovery(wait: { timeout, reply in
                        waits.append(timeout)
                        events.append("wait")
                        if waits.count == 1 { pending = reply }
                        else { reply(secondRunning) }
                    }, refresh: { reply in events.append("refresh"); reply(refreshCode) }, open: { reply in
                        events.append("open")
                        reply(false)
                    })
                    recovery.start(maintenanceExitCode: maintenanceCode) { replies.append($0) }
                    recovery.start(maintenanceExitCode: maintenanceCode) { _ in check(false, "second start cannot begin another sequence") }
                    if maintenanceCode == 0 {
                        expectEqual(events, ["wait"])
                        check(replies.isEmpty)
                        pending?(firstRunning)
                        if firstRunning {
                            expectEqual(events, ["wait"])
                            expectEqual(waits, [15])
                            expectEqual(replies, [true])
                        } else if refreshCode == 0 {
                            expectEqual(events, secondRunning ? ["wait", "refresh", "wait"] : ["wait", "refresh", "wait", "open"])
                            expectEqual(waits, [15, 10])
                            expectEqual(replies, [secondRunning])
                        } else {
                            expectEqual(events, ["wait", "refresh", "open"])
                            expectEqual(waits, [15])
                            expectEqual(replies, [false])
                        }
                    } else {
                        expectEqual(events, ["open"])
                        check(waits.isEmpty, "failed maintenance and approval must open without waiting")
                        expectEqual(replies, [false])
                    }
                    let completedEvents = events
                    recovery.start(maintenanceExitCode: 0) { _ in check(false) }
                    expectEqual(events, completedEvents)
                }
            }
        }
    }
}

@MainActor private func modalShutdownChecks() throws {
    var finished = false
    var failure: Error?
    DispatchQueue.main.async {
        MainActor.assumeIsolated {
            do {
                var queueDelivered = false
                DispatchQueue.main.async { queueDelivered = true }
                let shutdown = HistoryShutdown(emit: { _ in })
                check(shutdown.begin())
                var replies = 0
                let reply = TerminationReplyGuard()
                reply.arm { replies += 1 }
                shutdown.drain(timeout: 0.03) { reply.complete() }
                let empty = HistoryShutdown()
                var emptyReply = false
                empty.drain { emptyReply = true }
                let deadline = Date().addingTimeInterval(0.3)
                while Date() < deadline && (replies == 0 || !emptyReply) {
                    _ = RunLoop.main.run(mode: ShutdownRunLoop.modalMode, before: deadline)
                }
                check(!queueDelivered, "nested modal reproduces main-dispatch starvation")
                check(replies == 1, "drain ceiling delivers reply in modal mode")
                check(emptyReply, "empty drain completion also survives modal mode")
                shutdown.end()
                reply.complete()
                expectEqual(replies, 1)
                var ceiling: TimeInterval = 0
                var fallback: (() -> Void)?
                let emergency = TerminationReplyGuard(schedule: { delay, body in
                    ceiling = delay
                    fallback = body
                    ShutdownRunLoop.schedule(after: 0.01, body)
                })
                var emergencyReply = 0
                emergency.arm { emergencyReply += 1 }
                expectEqual(ceiling, 15)
                let guardDeadline = Date().addingTimeInterval(0.3)
                while emergencyReply == 0 && Date() < guardDeadline {
                    _ = RunLoop.main.run(mode: ShutdownRunLoop.modalMode, before: guardDeadline)
                }
                check(emergencyReply == 1, "independent fallback replies in modal mode")
                fallback?()
                expectEqual(emergencyReply, 1)
                try modalInstallationCheck()
            } catch { failure = error }
            finished = true
        }
    }
    let deadline = Date().addingTimeInterval(2)
    while !finished && Date() < deadline { _ = RunLoop.main.run(mode: .default, before: deadline) }
    check(finished)
    if let failure { throw failure }
}

@MainActor private final class ModalHelper: UpdateHelperLaunching {
    var isRunning = true
    func launch(at url: URL, completion: @escaping (Bool) -> Void) { completion(true) }
    func send(_ command: UpdateCommand, session: UUID) {}
}

@MainActor private func modalInstallationCheck() throws {
    let suite = "local.pult.checks.install-modal.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let shutdown = HistoryShutdown()
    var replies = 0
    var decision: NSApplication.TerminateReply?
    var controller: UpdateController!
    controller = UpdateController(preferences: UpdatePreferences(defaults: defaults), launcher: ModalHelper(), requestTermination: {
        decision = controller.prepareToTerminate(shutdown: shutdown) { replies += 1 }
    }, idleTime: { 120 }, hasOpenWindows: { false })
    controller.receive(.ready)
    controller.receive(.installationRequested)
    expectEqual(decision, .terminateLater)
    let deadline = Date().addingTimeInterval(0.3)
    while replies == 0 && Date() < deadline { _ = RunLoop.main.run(mode: ShutdownRunLoop.modalMode, before: deadline) }
    check(replies == 1, "actual update termination path replies inside nested modal loop")
}

@MainActor private func loginRevisionChecks() throws {
    let suite = "local.pult.checks.login-revision.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let agent = LoginServiceSpy()
    let legacy = LoginServiceSpy()
    let first = LoginLaunchController.registrationRevision(version: "4", plist: Data("first".utf8))
    let next = LoginLaunchController.registrationRevision(version: "5", plist: Data("first".utf8))
    let changedPlist = LoginLaunchController.registrationRevision(version: "5", plist: Data("second".utf8))
    check(first != next && next != changedPlist)
    LoginLaunchController(defaults: defaults, agent: agent, legacy: legacy, isManagedProcess: false, revision: first).bootstrap()
    expectEqual(defaults.string(forKey: LoginLaunchController.revisionKey), first)
    var events: [String] = []
    agent.onUnregister = { events.append("unregister completed") }
    agent.onRegister = { events.append("register") }
    var windowsOpen = true
    var prepared: ((Bool) -> Void)?
    var exits = 0
    var cancellations = 0
    let parent = LoginLaunchController(defaults: defaults, agent: agent, legacy: legacy, isManagedProcess: true, revision: next)
    parent.canHandoff = { !windowsOpen }
    parent.prepareForChange = { prepared = $0; events.append("prepare") }
    parent.afterChange = { exits += 1 }
    parent.cancelChange = { cancellations += 1 }
    parent.bootstrap()
    check(events.isEmpty && exits == 0, "open template editor defers registration handoff")
    check(parent.statusText.contains("Закройте окна"))
    windowsOpen = false
    parent.retryPendingChange()
    expectEqual(events, ["prepare"])
    windowsOpen = true
    prepared?(true)
    check(exits == 0 && cancellations == 1, "window opened during preparation cancels handoff before exit")
    windowsOpen = false
    parent.retryPendingChange()
    prepared?(true)
    expectEqual(exits, 1)
    check(!events.contains("register") && !events.contains("unregister completed"), "managed parent never unregisters itself")
    var fallbackReady = false
    let fallback = LoginLaunchController(defaults: defaults, agent: agent, legacy: legacy, isManagedProcess: false, revision: next)
    fallback.prepareForChange = { _ in check(false, "failed maintenance must not loop") }
    fallback.bootstrap { fallbackReady = true }
    check(fallbackReady && fallback.statusText.contains("Объекты входа"), "maintenance launch failure preserves manual UI")
    agent.deferUnregister = true
    let maintenance = LoginLaunchController(defaults: defaults, agent: agent, legacy: legacy, isManagedProcess: false, revision: next)
    var completed = false
    maintenance.performPendingChange { check($0); completed = true }
    check(!completed && !events.contains("register"), "register waits for asynchronous unregister completion")
    var timeoutFallbackReady = false
    fallback.bootstrap { timeoutFallbackReady = true }
    check(timeoutFallbackReady, "unregister timeout preserves manual UI")
    agent.onRegister = {
        events.append("register")
        let launched = LoginLaunchController(defaults: defaults, agent: agent, legacy: legacy, isManagedProcess: true, revision: next)
        launched.bootstrap()
    }
    agent.finishUnregister?()
    expectEqual(Array(events.suffix(2)), ["unregister completed", "register"])
    check(completed)
    check(defaults.object(forKey: "loginLaunchAwaitingManagedProcess") == nil, "RunAtLoad confirmation is not overwritten after register")
    expectEqual(defaults.string(forKey: LoginLaunchController.revisionKey), next)
    check(defaults.object(forKey: LoginLaunchController.choiceKey) == nil, "revision refresh preserves implicit user choice")
    events.removeAll()
    let managed = LoginLaunchController(defaults: defaults, agent: agent, legacy: legacy, isManagedProcess: true, revision: next)
    managed.prepareForChange = { _ in events.append("unexpected transfer") }
    managed.bootstrap()
    check(events.isEmpty, "same revision does not reregister or loop")
    let plistRefresh = LoginLaunchController(defaults: defaults, agent: agent, legacy: legacy, isManagedProcess: true, revision: changedPlist)
    plistRefresh.prepareForChange = { _ in events.append("plist refresh") }
    plistRefresh.bootstrap()
    expectEqual(events, ["plist refresh"])
    defaults.set(false, forKey: LoginLaunchController.choiceKey)
    events.removeAll()
    plistRefresh.bootstrap()
    check(events.isEmpty, "new revision does not override explicit opt-out")
    defaults.set(true, forKey: LoginLaunchController.choiceKey)
    agent.status = .requiresApproval
    plistRefresh.bootstrap()
    check(events.isEmpty, "OS denial is preserved across revisions")
    agent.status = .notRegistered
    var installTransfer = false
    let installed = LoginLaunchController(defaults: defaults, agent: agent, legacy: legacy, isManagedProcess: false, revision: changedPlist)
    installed.prepareForChange = { _ in installTransfer = true }
    installed.bootstrap(installed: true)
    check(installTransfer && agent.status == .enabled, "installer repairs registration then hands off before UI")
    defaults.removeObject(forKey: "loginLaunchAwaitingManagedProcess")
    agent.status = .enabled
    let deferred = LoginLaunchController(defaults: defaults, agent: agent, legacy: legacy, isManagedProcess: false, revision: changedPlist)
    deferred.canHandoff = { false }
    deferred.prepareForChange = { _ in check(false) }
    deferred.setEnabled(false)
    var resumedChoice = false
    let later = LoginLaunchController(defaults: defaults, agent: agent, legacy: legacy, isManagedProcess: true, revision: changedPlist)
    later.prepareForChange = { _ in resumedChoice = true }
    later.bootstrap()
    check(resumedChoice, "deferred opt-out survives ordinary exit with windows open")
    var launches = 0
    var helperExited = false
    let restart = UpdateInstallationResult(launch: { _, completion in
        launches += 1
        completion(launches > 1)
    }, exit: { helperExited = true })
    restart.complete(installedExpectedVersion: true)
    check(helperExited, "maintenance helper exits after bounded recovery failure")
    restart.complete(installedExpectedVersion: true)
    check(helperExited && launches == 1, "maintenance helper does not repeat failed recovery")
}

@MainActor private func installScriptChecks() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["python3", root.appendingPathComponent("scripts/check_install.py").path]
    try process.run()
    process.waitUntilExit()
    check(process.terminationStatus == 0, "install script must quiesce launchd and every bundle process before replacement")
}

@MainActor private func loginRegistrationRaceChecks() throws {
    let suite = "local.pult.checks.login-race.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let agent = LoginServiceSpy()
    let legacy = LoginServiceSpy()
    let parent = LoginLaunchController(defaults: defaults, agent: agent, legacy: legacy, isManagedProcess: false, revision: "new")
    parent.prepareForChange = { $0(true) }
    parent.afterChange = {}
    parent.setEnabled(true)
    agent.onRegister = {
        let managed = LoginLaunchController(defaults: defaults, agent: agent, legacy: legacy, isManagedProcess: true, revision: "new")
        managed.bootstrap()
        managed.canHandoff = { false }
        managed.prepareForChange = { _ in check(false) }
        managed.setEnabled(false)
    }
    let maintenance = LoginLaunchController(defaults: defaults, agent: agent, legacy: legacy, isManagedProcess: false, revision: "new")
    maintenance.performPendingChange { check($0) }
    var resumed = false
    let later = LoginLaunchController(defaults: defaults, agent: agent, legacy: legacy, isManagedProcess: true, revision: "new")
    later.prepareForChange = { _ in resumed = true }
    later.bootstrap()
    check(resumed, "old registration completion cannot erase newer deferred opt-out")
}

@MainActor private func loginRecoveryChecks() throws {
    let suite = "local.pult.checks.login-recovery.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let agent = LoginServiceSpy()
    let legacy = LoginServiceSpy()
    var time = Date(timeIntervalSince1970: 1000)
    let make = { LoginLaunchController(defaults: defaults, agent: agent, legacy: legacy, isManagedProcess: false, revision: "new", now: { time }) }
    defaults.set(true, forKey: LoginLaunchController.choiceKey)
    defaults.set(true, forKey: "loginLaunchAgentMigrated")
    defaults.set(true, forKey: "loginLaunchPendingChoice")
    defaults.set(time, forKey: "loginLaunchAwaitingManagedProcess")
    agent.status = .enabled
    agent.failRegister = true
    var attempts = 0
    agent.onRegister = { attempts += 1 }
    make().performPendingChange { check(!$0, "maintenance failed after unregister") }
    check(agent.status == .notRegistered)
    check(defaults.object(forKey: "loginLaunchPendingChoice") as? Bool == true, "failed maintenance preserves pending choice")
    let failed = make()
    failed.bootstrap()
    failed.bootstrap()
    expectEqual(attempts, 2)
    check(failed.statusText.contains("Объекты входа"))
    check(defaults.object(forKey: "loginLaunchPendingChoice") as? Bool == true)
    agent.failRegister = false
    make().bootstrap()
    expectEqual(attempts, 3)
    check(agent.status == .enabled, "next launch repairs failed unregister/register maintenance despite awaiting marker")
    check(defaults.object(forKey: "loginLaunchPendingChoice") == nil, "successful registration clears completed choice")
    defaults.set(time, forKey: "loginLaunchAwaitingManagedProcess")
    time.addTimeInterval(60)
    var transfers = 0
    let stale = make()
    stale.prepareForChange = { _ in transfers += 1 }
    stale.bootstrap()
    check(transfers == 1 && defaults.object(forKey: "loginLaunchAwaitingManagedProcess") == nil, "expired wait does not block bootstrap")
    defaults.set(true, forKey: "loginLaunchAwaitingManagedProcess")
    let oldMarker = make()
    oldMarker.prepareForChange = { _ in transfers += 1 }
    oldMarker.bootstrap()
    check(transfers == 2, "legacy untimed marker cannot block bootstrap")
    defaults.set(false, forKey: LoginLaunchController.choiceKey)
    defaults.set(true, forKey: "loginLaunchPendingChoice")
    defaults.set(true, forKey: "loginLaunchDeferredChoice")
    for status in [SMAppService.Status.notRegistered, .requiresApproval, .notFound] {
        agent.status = status
        make().bootstrap()
    }
    check(attempts == 3, "explicit opt-out never registers even with unfinished old enable")
    make().performPendingChange { check($0) }
    check(attempts == 3, "stale pending enable cannot override latest opt-out during maintenance")
    defaults.removeObject(forKey: "loginLaunchDeferredChoice")
    defaults.set(true, forKey: LoginLaunchController.choiceKey)
    agent.status = .requiresApproval
    agent.failRegister = true
    let approval = make()
    approval.bootstrap()
    approval.bootstrap()
    check(attempts == 4, "requiresApproval gets one registration attempt per launch")
    agent.status = .notRegistered
    agent.failRegister = false
    defaults.removeObject(forKey: "loginLaunchAwaitingManagedProcess")
    var uiOpened = false
    var handedOff = false
    var duplicateExit: Int32?
    agent.onRegister = {
        duplicateExit = AppExitPolicy.duplicate(acquired: false) {}
    }
    let repaired = make()
    repaired.prepareForChange = { $0(true) }
    repaired.afterChange = { handedOff = true }
    repaired.bootstrap { uiOpened = true }
    check(duplicateExit == 0 && handedOff && !uiOpened, "RunAtLoad duplicate cannot strand repaired manual process outside launchd")
    defaults.removeObject(forKey: "loginLaunchAwaitingManagedProcess")
    agent.status = .notRegistered
    legacy.status = .enabled
    var legacyUnregistered = false
    legacy.onUnregister = { legacyUnregistered = true }
    var migrationHandedOff = false
    let migration = make()
    migration.prepareForChange = { $0(true) }
    migration.afterChange = { migrationHandedOff = true }
    migration.bootstrap { check(false, "legacy migration cannot open UI before handoff") }
    check(migrationHandedOff && !legacyUnregistered && agent.status == .notRegistered, "old mainApp must not unregister its own running process")
    legacy.status = .notRegistered
    agent.status = .enabled
    agent.deferUnregister = true
    var racedRegistrations = 0
    agent.onRegister = { racedRegistrations += 1 }
    defaults.set(true, forKey: "loginLaunchPendingChoice")
    let raced = make()
    raced.performPendingChange { check($0) }
    defaults.set(false, forKey: LoginLaunchController.choiceKey)
    defaults.set(false, forKey: "loginLaunchDeferredChoice")
    agent.finishUnregister?()
    check(racedRegistrations == 0 && defaults.object(forKey: "loginLaunchDeferredChoice") as? Bool == false, "latest opt-out during unregister prevents stale registration")
    for kickResult in [LaunchAgentRestart.Result.started, .failed, .notRegistered] {
        var kicks = 0
        var opens = 0
        var replies = 0
        var waitReply: ((Bool) -> Void)?
        let recovery = LaunchAgentRecovery(kick: { reply in kicks += 1; reply(kickResult) }, wait: { timeout, reply in
            expectEqual(timeout, 10)
            waitReply = reply
        }, open: { reply in opens += 1; reply(false) })
        recovery.start(useAgent: true) { check(!$0); replies += 1 }
        if kickResult == .started {
            check(opens == 0 && replies == 0, "kickstart waits for host before fallback")
            waitReply?(false)
        }
        recovery.start(useAgent: true) { _ in check(false) }
        check(kicks == 1 && opens == 1 && replies == 1, "failed agent launch falls back once without repeated kickstart")
    }
    var opened = false
    var finished = false
    let success = LaunchAgentRecovery(kick: { $0(.started) }, wait: { _, reply in reply(true) }, open: { _ in opened = true })
    success.start(useAgent: true) { finished = $0 }
    check(finished && !opened, "confirmed managed host needs no LaunchServices fallback")
}
