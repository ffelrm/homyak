import AppKit
import HomyakCore
import HomyakUpdates
import HomyakUpdateProtocol

@MainActor private final class UpdateSpy: UpdateControlling {
    var checks = false
    var installation = false
    var requests = 0
    func setAutomaticUpdatesEnabled(_ enabled: Bool) { checks = enabled; installation = enabled }
    func checkForUpdates() { requests += 1 }
    func installNow() {}
}

@MainActor private final class HelperSpy: UpdateHelperLaunching {
    var launches = 0
    var commands: [UpdateCommand] = []
    var succeeds = true
    var isRunning = false
    var cancellationLaunches = 0
    var sessions: [UUID] = []
    var didLaunch: (() -> Void)?
    var deferLaunch = false
    var pendingLaunch: (() -> Void)?
    func launch(at url: URL, completion: @escaping (Bool) -> Void) {
        launches += 1
        let finish = {
            self.isRunning = self.succeeds
            completion(self.succeeds)
            if self.succeeds { self.didLaunch?() }
        }
        if deferLaunch { pendingLaunch = finish } else { finish() }
    }
    func send(_ command: UpdateCommand, session: UUID) {
        commands.append(command)
        sessions.append(session)
        if command == .cancel { cancellationLaunches += 1 }
    }
    func handshake(with controller: UpdateController) {
        didLaunch = { [weak controller, weak self] in
            controller?.receiveHello(UUID())
            if self?.commands.last != .relaunch { controller?.receive(self?.commands.last == .cancel ? .cancelling : .started) }
        }
    }
}

@MainActor private final class UpdateWindowFixture: NSWindow {
    var fixtureVisible = false
    var fixtureMinimized = false
    var fixtureSheet: NSWindow?
    override var isVisible: Bool { fixtureVisible }
    override var isMiniaturized: Bool { fixtureMinimized }
    override var attachedSheet: NSWindow? { fixtureSheet }
}

@MainActor func updateChecks() throws {
    try launchHandoffChecks()
    try updateHandshakeChecks()
    try updateShutdownChecks()
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let info = try require(try PropertyListSerialization.propertyList(from: Data(contentsOf: root.appendingPathComponent("Resources/Info.plist")), format: nil) as? [String: Any])
    for key in ["SUEnableAutomaticChecks", "SUAutomaticallyUpdate"] {
        check(info[key] as? Bool == true, key)
    }
    expectEqual(info["SUScheduledCheckInterval"] as? Int, 21600)
    check((info["CFBundleVersion"] as? String).flatMap(Int.init).map { $0 >= 3 } == true, "CFBundleVersion is a growing build number")
    check((info["CFBundleShortVersionString"] as? String)?.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil, "CFBundleShortVersionString is x.y.z")
    expectEqual(info["SUFeedURL"] as? String, "https://github.com/ffelrm/homyak/releases/latest/download/appcast.xml")
    let entitlements = try require(try PropertyListSerialization.propertyList(from: Data(contentsOf: root.appendingPathComponent("Resources/Homyak.entitlements")), format: nil) as? [String: Any])
    check(entitlements["com.apple.security.network.client"] == nil)
    check(entitlements["com.apple.security.temporary-exception.mach-lookup.global-name"] == nil)
    check(entitlements["com.apple.security.cs.disable-library-validation"] == nil)
    check(info["SUEnableDownloaderService"] == nil && info["SUEnableInstallerLauncherService"] == nil)

    let suite = "local.pult.checks.updates.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = UpdatePreferences(defaults: defaults)
    let spy = UpdateSpy()
    preferences.controller = spy
    check(preferences.isEnabled && spy.checks && spy.installation)
    preferences.checkForUpdates()
    expectEqual(spy.requests, 1)
    preferences.isEnabled = false
    check(!spy.checks && !spy.installation)
    preferences.checkForUpdates()
    expectEqual(spy.requests, 1)
    check(!UpdatePreferences(defaults: defaults).isEnabled)
    preferences.isEnabled = true
    check(spy.checks && spy.installation)
    preferences.checkForUpdates()
    expectEqual(spy.requests, 2)

    var clock = 1000.0
    var idle = 119.9
    var open = false
    let policy = UpdateInstallationPolicy(now: { clock }, idleTime: { idle }, hasOpenWindows: { open })
    check(!policy.canInstallNow && !policy.canInstallOnQuit)
    policy.updateReady()
    check(!policy.canInstallNow && policy.canInstallOnQuit)
    idle = 120
    check(policy.canInstallNow)
    open = true
    check(!policy.canInstallNow && policy.canInstallOnQuit)
    open = false
    clock = 999
    check(!policy.canInstallNow)
    clock = 1001
    check(policy.canInstallNow)
    idle = .infinity
    check(!policy.canInstallNow)
    idle = .nan
    check(!policy.canInstallNow)
    idle = 200
    policy.isEnabled = false
    check(!policy.canInstallNow && !policy.canInstallOnQuit)
    policy.isEnabled = true
    check(policy.canInstallNow)
    policy.reset()
    check(!policy.canInstallNow && !policy.canInstallOnQuit)

    let session = UUID()
    for command in UpdateCommand.allCases {
        expectEqual(UpdateChannel.command(UpdateChannel.encode(command.rawValue, session: session), session: session), command)
    }
    for state in UpdateState.allCases {
        expectEqual(UpdateChannel.state(UpdateChannel.encode(state.rawValue, session: session), session: session), state)
    }
    for value in ["", "../install", "check:install", "install\n", "run /bin/sh", "ready"] {
        check(UpdateChannel.command(UpdateChannel.encode(value, session: session), session: session) == nil)
    }
    check(UpdateChannel.command(UpdateChannel.encode("install", session: UUID()), session: session) == nil)
    check(UpdateChannel.command(["command": "install"], session: session) == nil)

    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let app = temporary.appendingPathComponent("Fixture.app")
    try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
    let launcher = HelperSpy()
    preferences.isEnabled = false
    var terminationRequests = 0
    var terminationAttempt: () -> Void = {}
    let controller = UpdateController(preferences: preferences, launcher: launcher, requestTermination: { terminationRequests += 1; terminationAttempt() }, now: { clock }, idleTime: { idle }, hasOpenWindows: { open })
    launcher.handshake(with: controller)
    controller.start()
    expectEqual(launcher.launches, 0)
    check(!controller.helperRunning)
    check(controller.prepareToTerminate() == .terminateNow, "ordinary quit with automatic updates disabled is allowed")
    preferences.checkForUpdates()
    check(launcher.commands.isEmpty)
    preferences.isEnabled = true
    expectEqual(launcher.launches, 1)
    check(controller.helperRunning)
    check(controller.prepareToTerminate() == .terminateNow, "ordinary quit without an update is allowed")
    preferences.checkForUpdates()
    check(launcher.commands.contains(.check))
    open = true
    controller.receive(.ready)
    controller.receive(.error)
    open = false
    idle = 120
    controller.tick()
    controller.receive(.installationRequested)
    expectEqual(terminationRequests, 0)
    check(!launcher.commands.contains(.install), "failed staged update cannot request termination at next idle")
    open = true
    controller.receive(.ready)
    check(!launcher.commands.contains(.install))
    controller.receive(.installationRequested)
    expectEqual(terminationRequests, 0)
    check(controller.prepareToTerminate() == .terminateNow, "ordinary quit with a prepared update and no installation request is allowed with an open window")
    open = false
    idle = 119
    controller.receive(.installationRequested)
    expectEqual(terminationRequests, 0)
    check(controller.prepareToTerminate() == .terminateNow, "ordinary quit with a prepared update requires no idle time")
    idle = 120
    controller.tick()
    check(launcher.commands.contains(.install))
    terminationAttempt = { [weak controller] in
        open = true
        check(controller?.prepareToTerminate() == .terminateCancel, "installation termination rechecks open windows")
    }
    controller.receive(.installationRequested)
    expectEqual(terminationRequests, 1)
    check(controller.prepareToTerminate() == .terminateNow, "ordinary quit after declined installation remains allowed")
    open = false
    terminationAttempt = { [weak controller] in
        idle = 119
        check(controller?.prepareToTerminate() == .terminateCancel, "installation termination rechecks idle time")
    }
    controller.receive(.installationRequested)
    expectEqual(terminationRequests, 2)
    check(controller.prepareToTerminate() == .terminateNow)
    idle = 120
    terminationAttempt = {}
    controller.receive(.installationRequested)
    expectEqual(terminationRequests, 3)
    open = true
    check(controller.prepareToTerminate() == .terminateNow, "an unconsumed installation request cannot classify a later ordinary quit")
    open = false
    terminationAttempt = { [weak controller] in
        check(controller?.prepareToTerminate() == .terminateNow, "current installation request can terminate an idle host without windows")
    }
    controller.receive(.installationRequested)
    expectEqual(terminationRequests, 4)
    terminationAttempt = {}
    let beforeExit = launcher.commands.count
    controller.applicationWillTerminate()
    expectEqual(launcher.commands.count, beforeExit)
    preferences.isEnabled = false
    check(launcher.commands.last == .stop)
    controller.receive(.stopped)
    check(controller.helperRunning, "stopped notification cannot prove process termination")
    check(controller.prepareToTerminate() == .terminateNow)
    clock += 31
    controller.tick()
    check(controller.helperRunning, "timeout cannot change actual process liveness")
    check(controller.prepareToTerminate() == .terminateNow, "unconfirmed cancellation never blocks user quit")
    launcher.isRunning = false
    preferences.isEnabled = true
    controller.receive(.ready)
    launcher.isRunning = false
    preferences.isEnabled = false
    expectEqual(launcher.cancellationLaunches, 1)
    check(controller.prepareToTerminate() == .terminateNow)
    launcher.isRunning = false
    controller.tick()
    check(!controller.helperRunning)
    let launchesAfterCancel = launcher.launches
    controller.receive(.stopped)
    expectEqual(launcher.launches, launchesAfterCancel)
    launcher.succeeds = false
    preferences.isEnabled = true
    check(!controller.helperRunning)
    check(controller.prepareToTerminate() == .terminateNow)

    check(!UpdateInstallationResult.canResolve(installedExpectedVersion: false, hostIsRunning: true, installationRequested: true, failed: true), "failure after veto does not reopen a running host")
    check(UpdateInstallationResult.canResolve(installedExpectedVersion: false, hostIsRunning: false, installationRequested: true, failed: true), "failure before Stage2 restores host after confirmed exit")
    check(!UpdateInstallationResult.canResolve(installedExpectedVersion: false, hostIsRunning: false, installationRequested: false, failed: true), "ordinary download failure cannot launch host")
    check(UpdateInstallationResult.canResolve(installedExpectedVersion: true, hostIsRunning: false, installationRequested: true, failed: false))

    var launchResults: [Bool] = []
    var launchReply: ((Bool) -> Void)?
    var helperExited = false
    let failedResult = UpdateInstallationResult(launch: { failed, completion in
        launchResults.append(failed)
        launchReply = completion
    }, exit: { helperExited = true })
    failedResult.complete(installedExpectedVersion: false)
    expectEqual(launchResults, [true])
    check(!helperExited)
    launchReply?(false)
    check(helperExited, "failed bounded recovery exits without retry")
    failedResult.complete(installedExpectedVersion: false)
    expectEqual(launchResults.count, 1)
    check(helperExited && failedResult.finished)
    let restored = UpdateController(preferences: preferences, launcher: HelperSpy(), restoredFailure: true, hasOpenWindows: { false })
    restored.start()
    restored.receive(.started)
    expectEqual(preferences.status, UpdateInstallationResult.failureMessage)
    restored.applicationWillTerminate()
    helperExited = false
    launchResults = []
    let successfulResult = UpdateInstallationResult(launch: { failed, completion in
        launchResults.append(failed)
        launchReply = completion
    }, exit: { helperExited = true })
    successfulResult.complete(installedExpectedVersion: true)
    expectEqual(launchResults, [false])
    check(!helperExited, "helper waits for new host launch acknowledgement")
    launchReply?(true)
    check(helperExited && successfulResult.finished)
    successfulResult.complete(installedExpectedVersion: true)
    expectEqual(launchResults.count, 1)

    for installed in [false, true] {
        var ordinaryExitCompleted = false
        let ordinaryResult = UpdateInstallationResult(launch: { _, _ in
            check(false)
        }, exit: { ordinaryExitCompleted = true })
        ordinaryResult.complete(installedExpectedVersion: installed, relaunch: false)
        check(ordinaryExitCompleted)
        check(ordinaryResult.finished)
        expectEqual(ordinaryResult.failed, !installed)
    }

    let settingsWindow = UpdateWindowFixture()
    let snippetEditor = UpdateWindowFixture()
    let statusWindow = UpdateWindowFixture()
    statusWindow.fixtureVisible = true
    let windows = [settingsWindow, snippetEditor, statusWindow]
    check(UpdateController.hasOpenWindows(windows))
    check(!UpdateController.hasOpenWindows(windows, statusItemWindow: statusWindow))
    let windowPolicy = UpdateInstallationPolicy(now: { clock }, idleTime: { 300 }, hasOpenWindows: { UpdateController.hasOpenWindows(windows, statusItemWindow: statusWindow) })
    windowPolicy.updateReady()
    for window in [settingsWindow, snippetEditor] {
        window.fixtureVisible = true
        check(!windowPolicy.canInstallNow && windowPolicy.canInstallOnQuit)
        window.fixtureVisible = false
    }
    settingsWindow.fixtureMinimized = true
    check(!windowPolicy.canInstallNow)
    settingsWindow.fixtureMinimized = false
    settingsWindow.fixtureSheet = snippetEditor
    check(!windowPolicy.canInstallNow)
    settingsWindow.fixtureSheet = nil
    check(windowPolicy.canInstallNow)

    let builtInfo = try require(try PropertyListSerialization.propertyList(from: Data(contentsOf: root.appendingPathComponent("build/app.noindex/Hamster.app/Contents/Info.plist")), format: nil) as? [String: Any])
    expectEqual(builtInfo["CFBundleDisplayName"] as? String, "Hamster")
    expectEqual(builtInfo["CFBundleIdentifier"] as? String, "local.pult")
    let brath = root.appendingPathComponent("build/app.noindex/Hamster.app/Contents/Helpers/Brath.app")
    let brathInfo = try require(try PropertyListSerialization.propertyList(from: Data(contentsOf: brath.appendingPathComponent("Contents/Info.plist")), format: nil) as? [String: Any])
    expectEqual(brathInfo["CFBundleIdentifier"] as? String, "local.pult.brath")
    expectEqual(brathInfo["CFBundleExecutable"] as? String, "Brath")
    check(FileManager.default.isExecutableFile(atPath: brath.appendingPathComponent("Contents/MacOS/Brath").path))
    let script = root.appendingPathComponent("scripts/release_support.py")
    func run(_ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", script.path] + arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }
    check(try run(["check-security", root.appendingPathComponent("build/app.noindex/Hamster.app").path]) == 0, "built main retains library validation; isolated helper links Sparkle and has no sensitive API symbols")
    let unsafeApp = temporary.appendingPathComponent("Unsafe.app")
    try FileManager.default.copyItem(at: root.appendingPathComponent("build/app.noindex/Hamster.app"), to: unsafeApp)
    let brathInfoURL = unsafeApp.appendingPathComponent("Contents/Helpers/Brath.app/Contents/Info.plist")
    var wrongBrathInfo = brathInfo
    wrongBrathInfo["CFBundleIdentifier"] = "local.pult.wrong"
    try PropertyListSerialization.data(fromPropertyList: wrongBrathInfo, format: .xml, options: 0).write(to: brathInfoURL)
    check(try run(["check-security", unsafeApp.path]) != 0, "выпуск отклоняет неверный идентификатор Brath")
    try PropertyListSerialization.data(fromPropertyList: brathInfo, format: .xml, options: 0).write(to: brathInfoURL)
    let unsafeInfoURL = unsafeApp.appendingPathComponent("Contents/Info.plist")
    let originalInfo = try Data(contentsOf: unsafeInfoURL)
    var testInfo = try require(try PropertyListSerialization.propertyList(from: originalInfo, format: nil) as? [String: Any])
    testInfo["HOMYAKLocalUpdateTesting"] = true
    try PropertyListSerialization.data(fromPropertyList: testInfo, format: .xml, options: 0).write(to: unsafeInfoURL)
    check(try run(["check-security", unsafeApp.path]) != 0, "release rejects the test idle bypass marker")
    try originalInfo.write(to: unsafeInfoURL)
    let unsafeRights = temporary.appendingPathComponent("unsafe.entitlements")
    let baselineRights = try require(try PropertyListSerialization.propertyList(from: Data(contentsOf: root.appendingPathComponent("Resources/Homyak.entitlements")), format: nil) as? [String: Any])
    func signFixture(_ rights: [String: Any], at target: URL? = nil, runtime: Bool = true) throws {
        try PropertyListSerialization.data(fromPropertyList: rights, format: .xml, options: 0).write(to: unsafeRights)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = ["--force"] + (runtime ? ["--options", "runtime"] : []) + ["--sign", "-", "--entitlements", unsafeRights.path, (target ?? unsafeApp).path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        check(process.terminationStatus == 0)
    }
    try signFixture(baselineRights, runtime: false)
    check(try run(["check-security", unsafeApp.path]) != 0, "release rejects a main executable without hardened runtime")
    try signFixture(baselineRights)
    check(try run(["check-security", unsafeApp.path]) == 0, "ad-hoc signing retains hardened runtime")
    let unsafeBrath = unsafeApp.appendingPathComponent("Contents/Helpers/Brath.app")
    for rights in [[String: Bool](), ["com.apple.security.app-sandbox": true, "com.apple.security.network.client": true]] {
        try signFixture(rights, at: unsafeBrath)
        check(try run(["check-security", unsafeApp.path]) != 0, "выпуск требует песочницу Brath без дополнительных прав")
    }
    try signFixture(["com.apple.security.app-sandbox": true], at: unsafeBrath)
    for key in ["com.apple.security.cs.disable-library-validation", "com.apple.security.network.client"] {
        var rights = baselineRights
        rights[key] = true
        try signFixture(rights)
        check(try run(["check-security", unsafeApp.path]) != 0, "release rejects unsafe main entitlement: \(key)")
    }
    let unsafeBinary = unsafeApp.appendingPathComponent("Contents/MacOS/Pult")
    try FileManager.default.removeItem(at: unsafeBinary)
    try FileManager.default.copyItem(at: unsafeApp.appendingPathComponent("Contents/Helpers/HomyakUpdater.app/Contents/MacOS/HomyakUpdater"), to: unsafeBinary)
    try signFixture(baselineRights)
    check(try run(["check-security", unsafeApp.path]) != 0, "release rejects a main executable linked to Sparkle")
    let feedCheck = Process()
    feedCheck.executableURL = root.appendingPathComponent("scripts/release.sh")
    feedCheck.arguments = ["--dry-run"]
    var feedEnvironment = ProcessInfo.processInfo.environment
    feedEnvironment["HOMYAK_FEED_URL"] = "http://127.0.0.1:8765/appcast.xml"
    feedCheck.environment = feedEnvironment
    feedCheck.standardOutput = FileHandle.nullDevice
    feedCheck.standardError = FileHandle.nullDevice
    try feedCheck.run()
    feedCheck.waitUntilExit()
    check(feedCheck.terminationStatus != 0)

    let current = temporary.appendingPathComponent("current.plist")
    let previous = temporary.appendingPathComponent("previous.plist")
    func writeVersion(_ version: String, to url: URL) throws {
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleVersion": version], format: .xml, options: 0).write(to: url)
    }
    try writeVersion("2", to: current)
    try writeVersion("1", to: previous)
    check(try run(["check-version", current.path, previous.path]) == 0)
    try writeVersion("2", to: previous)
    check(try run(["check-version", current.path, previous.path]) != 0)

    let metadata = temporary.appendingPathComponent("signature.txt")
    let generated = temporary.appendingPathComponent("host.entitlements")
    func signingRights(_ team: String) throws -> [String: Any] {
        try "TeamIdentifier=\(team)\n".write(to: metadata, atomically: true, encoding: .utf8)
        check(try run(["signing-entitlements", root.appendingPathComponent("Resources/HomyakUpdater.entitlements").path, metadata.path, generated.path]) == 0)
        return try require(try PropertyListSerialization.propertyList(from: Data(contentsOf: generated), format: nil) as? [String: Any])
    }
    let localRights = try signingRights("not set")
    check(localRights["com.apple.security.cs.disable-library-validation"] as? Bool == true)
    check(localRights["com.apple.security.network.client"] == nil)
    check(localRights["com.apple.security.app-sandbox"] == nil)
    let developerRights = try signingRights("ABCDE12345")
    check(developerRights["com.apple.security.cs.disable-library-validation"] == nil)
    check(developerRights["com.apple.security.network.client"] == nil)
    try Data().write(to: metadata)
    check(try run(["signing-entitlements", root.appendingPathComponent("Resources/HomyakUpdater.entitlements").path, metadata.path, generated.path]) != 0)

    for option in ["--local", ""] {
        for variable in ["HOMYAK_SPARKLE_PUBLIC_KEY_FILE", "HOMYAK_SPARKLE_KEY_FILE"] {
            for value in ["", "/test-only-key"] {
                let process = Process()
                process.executableURL = root.appendingPathComponent("scripts/release.sh")
                process.arguments = option.isEmpty ? [] : [option]
                var environment = ProcessInfo.processInfo.environment
                environment.removeValue(forKey: "HOMYAK_SPARKLE_PUBLIC_KEY_FILE")
                environment.removeValue(forKey: "HOMYAK_SPARKLE_KEY_FILE")
                environment[variable] = value
                process.environment = environment
                let output = Pipe()
                process.standardError = output
                process.standardOutput = FileHandle.nullDevice
                try process.run()
                let message = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                check(process.terminationStatus != 0 && message.contains("\(variable) разрешён только с --dry-run"))
            }
        }
    }
    check(try run(["check-release-environment", "dry"]) == 0)
    let canonical = temporary.appendingPathComponent("committed-key.txt")
    let working = temporary.appendingPathComponent("working-key.txt")
    let key = Data(repeating: 1, count: 32).base64EncodedString()
    let otherKey = Data(repeating: 2, count: 32).base64EncodedString()
    try key.write(to: canonical, atomically: true, encoding: .utf8)
    try key.write(to: working, atomically: true, encoding: .utf8)
    func writePublicKey(_ value: String) throws {
        try PropertyListSerialization.data(fromPropertyList: ["SUPublicEDKey": value], format: .xml, options: 0).write(to: generated)
    }
    try writePublicKey(key)
    check(try run(["check-release-key", generated.path, working.path, canonical.path]) == 0)
    try writePublicKey(otherKey)
    check(try run(["check-release-key", generated.path, working.path, canonical.path]) != 0)
    try otherKey.write(to: working, atomically: true, encoding: .utf8)
    check(try run(["check-release-key", generated.path, working.path, canonical.path]) != 0, "matching substituted pair cannot replace committed key")
    try writePublicKey(key)
    check(try run(["check-release-key", generated.path, working.path, canonical.path]) != 0)
    try writeVersion("3", to: previous)
    check(try run(["check-version", current.path, previous.path]) != 0)

    let manifest = try require(try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("scripts/sparkle-files.json"))) as? [String: Any])
    let helperContents = "Contents/Helpers/HomyakUpdater.app/Contents"
    let brathContents = "Contents/Helpers/Brath.app/Contents"
    let framework = app.appendingPathComponent(helperContents + "/Frameworks/Sparkle.framework")
    for (path, type) in manifest.sorted(by: { $0.key.count < $1.key.count }) {
        let url = framework.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let link = type as? [String: String], let target = link["link"] {
            try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: target)
        } else if type as? String == "directory" {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } else {
            try Data().write(to: url)
        }
    }
    for path in ["Contents/Library/LaunchAgents/local.pult.agent.plist", "Contents/Resources/ThirdParty/LiveKit-Aura-NOTICE.txt", "Contents/Resources/layout-lexicon-shared.txt", "Contents/Resources/whats-new.txt", "Contents/MacOS/Pult", "Contents/_CodeSignature/CodeResources", helperContents + "/Info.plist", helperContents + "/MacOS/HomyakUpdater", helperContents + "/_CodeSignature/CodeResources", helperContents + "/Resources/cancel-appcast.xml"] {
        let url = app.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: url)
    }
    for path in [brathContents + "/Info.plist", brathContents + "/MacOS/Brath", brathContents + "/_CodeSignature/CodeResources"] {
        let url = app.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: url)
    }
    for resources in ["Contents/Resources", helperContents + "/Resources"] {
        for language in ["ru", "en"] {
            let url = app.appendingPathComponent(resources + "/" + language + ".lproj/InfoPlist.strings")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
    }
    check(try run(["check-files", app.path]) == 0)
    let brathBinary = app.appendingPathComponent(brathContents + "/MacOS/Brath")
    try FileManager.default.removeItem(at: brathBinary)
    check(try run(["check-files", app.path]) != 0, "выпуск требует бинарь Brath")
    try Data().write(to: brathBinary)
    let extra = app.appendingPathComponent("Contents/layout-seed.txt")
    try Data("private".utf8).write(to: extra)
    check(try run(["check-files", app.path]) != 0)
    try FileManager.default.removeItem(at: extra)
    let frameworkExtra = framework.appendingPathComponent("Versions/B/layout-seed.txt")
    try Data("private".utf8).write(to: frameworkExtra)
    check(try run(["check-files", app.path]) != 0)
    try FileManager.default.removeItem(at: frameworkExtra)
    let link = framework.appendingPathComponent("Versions/Current")
    try FileManager.default.removeItem(at: link)
    try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/tmp")
    check(try run(["check-files", app.path]) != 0)
}

@MainActor private func updateShutdownChecks() throws {
    for mode in ["quit", "idle", "immediate"] {
        let installation = mode != "quit"
        let immediate = mode == "immediate"
        for timedOut in [false, true] {
            let suite = "HomyakUpdateShutdownChecks." + UUID().uuidString
            let defaults = try require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let preferences = UpdatePreferences(defaults: defaults)
            let launcher = HelperSpy()
            var timeout: (() -> Void)?
            var timeoutDelay: TimeInterval?
            var replies = 0
            var open = true
            var request: () -> Void = {}
            let shutdown = HistoryShutdown(schedule: { delay, body in timeoutDelay = delay; timeout = body }, deliver: { $0() }, emit: { _ in })
            let controller = UpdateController(preferences: preferences, launcher: launcher, requestTermination: { request() }, now: { 1000 }, idleTime: { immediate ? 0 : 120 }, hasOpenWindows: { open })
            launcher.handshake(with: controller)
            controller.start()
            check(shutdown.begin())
            let export = try require(shutdown.reserve())
            controller.receive(.ready)
            request = { [weak controller] in
                check(controller?.prepareToTerminate(shutdown: shutdown, reply: { replies += 1 }) == .terminateLater)
            }
            if immediate {
                preferences.installNow()
                check(launcher.commands.contains(.install))
                controller.receive(.installationRequested)
            } else if installation {
                controller.receive(.installationRequested)
                check(shutdown.isAccepting, "rejected installation cannot begin shutdown drain")
                check(timeout == nil)
                open = false
                controller.receive(.installationRequested)
            } else {
                check(controller.prepareToTerminate(shutdown: shutdown, reply: { replies += 1 }) == .terminateLater, "ordinary quit drains even with a window open")
            }
            check(!shutdown.isAccepting)
            expectEqual(timeoutDelay, 10)
            check(replies == 0, "no termination reply before history and export finish")
            let commandsBeforeDrain = launcher.commands.count
            controller.tick()
            controller.receive(.installationRequested)
            check(controller.prepareToTerminate(shutdown: shutdown, reply: { replies += 100 }) == .terminateLater)
            check(launcher.commands.count == commandsBeforeDrain, "drain cannot start another installation or stop helper")
            if timedOut {
                timeout?()
                check(replies == 1, "installation and ordinary exit both have a ten second bound")
                shutdown.end()
                shutdown.end(operation: export)
            } else {
                shutdown.end()
                check(replies == 0, "started export still holds shutdown")
                shutdown.end(operation: export)
                expectEqual(replies, 1)
                timeout?()
            }
            expectEqual(replies, 1)
            controller.applicationWillTerminate()
            if installation {
                check(launcher.commands.count == commandsBeforeDrain, "helper survives asynchronous installation shutdown")
            } else {
                check(launcher.commands.last == .quit, "ordinary shutdown remains ordinary after drain")
            }
            request = {}
        }
    }
}

@MainActor private func updateHandshakeChecks() throws {
    var clock = 0.0
    var handshake = UpdateHelperHandshake(now: { clock })
    check(handshake.mode == nil, "no-argument helper creates an unbound session")
    expectEqual(UpdateChannel.helloSession(UpdateChannel.encode("hello", session: handshake.session)), handshake.session)
    for value in ["hello", "bad:hello", handshake.session.uuidString + ":hello:check", handshake.session.uuidString + ":alive"] {
        check(UpdateChannel.helloSession(value) == nil)
    }
    for command in [UpdateCommand.check, .install, .stop, .quit, .ping] {
        check(!handshake.receive(command), "unbound helper cannot act before mode handshake")
    }
    check(handshake.receive(.start))
    check(!handshake.receive(.cancel), "bound mode cannot be changed")
    clock = 100
    check(!handshake.expired, "bound helper has no handshake timeout")
    var cancellation = UpdateHelperHandshake(now: { clock })
    check(cancellation.session != handshake.session)
    check(cancellation.receive(.cancel))
    check(cancellation.mode == .cancel, "cancellation needs no launch arguments")
    var abandoned = UpdateHelperHandshake(now: { clock })
    clock += 9.99
    check(!abandoned.expired)
    clock += 0.01
    check(abandoned.expired)
    check(!abandoned.receive(.start) && !abandoned.receive(.cancel), "expired helper cannot bind")

    for disableBeforeHello in [false, true] {
        let suite = "HomyakHandshakeChecks." + UUID().uuidString
        let defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = UpdatePreferences(defaults: defaults)
        let launcher = HelperSpy()
        let controller = UpdateController(preferences: preferences, launcher: launcher, now: { clock }, hasOpenWindows: { true })
        controller.start()
        expectEqual(launcher.launches, 1)
        check(launcher.commands.isEmpty, "launch API has no session or mode arguments")
        if disableBeforeHello { preferences.isEnabled = false }
        let session = UUID()
        controller.receiveHello(session)
        expectEqual(launcher.commands, [disableBeforeHello ? .cancel : .start])
        expectEqual(launcher.sessions, [session])
        controller.receiveHello(UUID())
        expectEqual(launcher.commands.count, 1)
        controller.receiveHello(session)
        check(launcher.commands.count == 2, "lost acknowledgement can retry handshake")
        controller.receive(disableBeforeHello ? .cancelling : .started)
        controller.receiveHello(session)
        expectEqual(launcher.commands.count, 2)
        if !disableBeforeHello {
            preferences.isEnabled = false
            check(launcher.commands.last == .stop)
            let count = launcher.commands.count
            controller.receiveHello(session)
            check(launcher.commands.count == count, "old process hello cannot bind cancellation replacement")
            let replacement = UUID()
            controller.receiveHello(replacement)
            check(launcher.commands.last == .cancel && launcher.sessions.last == replacement)
            controller.receive(.cancelling)
        }
        controller.receive(.stopped)
        check(controller.helperRunning, "handshake does not weaken process liveness checks")
        check(controller.prepareToTerminate() == .terminateNow)
        controller.applicationWillTerminate()
    }
    let suite = "HomyakHandshakeTimeout." + UUID().uuidString
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = UpdatePreferences(defaults: defaults)
    let launcher = HelperSpy()
    let controller = UpdateController(preferences: preferences, launcher: launcher, now: { clock }, hasOpenWindows: { true })
    controller.start()
    clock += 10
    controller.tick()
    controller.receiveHello(UUID())
    check(launcher.commands.isEmpty, "timed out host ignores late hello")
    check(preferences.status.contains("недоступны"))
    check(controller.prepareToTerminate() == .terminateNow)
    controller.applicationWillTerminate()
}

@MainActor private func launchHandoffChecks() throws {
    let delayedSuite = "HomyakDelayedHandoff." + UUID().uuidString
    let delayedDefaults = try require(UserDefaults(suiteName: delayedSuite))
    defer { delayedDefaults.removePersistentDomain(forName: delayedSuite) }
    let delayedHelper = HelperSpy()
    delayedHelper.deferLaunch = true
    let delayed = UpdateController(preferences: UpdatePreferences(defaults: delayedDefaults), launcher: delayedHelper, hasOpenWindows: { false })
    delayed.start()
    delayed.prepareForLaunchChange { _ in }
    delayedHelper.pendingLaunch?()
    delayed.receiveHello(UUID())
    check(delayedHelper.commands.last == .cancel, "asynchronous launch preserves cancellation intent")
    delayed.applicationWillTerminate()
    for enabled in [false, true] {
        let suite = "HomyakLaunchHandoff." + UUID().uuidString
        let defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = UpdatePreferences(defaults: defaults)
        preferences.isEnabled = enabled
        let helper = HelperSpy()
        let controller = UpdateController(preferences: preferences, launcher: helper, hasOpenWindows: { false })
        helper.handshake(with: controller)
        controller.start()
        var result: Bool?
        controller.prepareForLaunchChange { result = $0 }
        if enabled {
            check(result == nil && helper.commands.last == .stop)
            controller.receiveHello(UUID())
            check(helper.commands.last == .cancel)
            controller.receive(.cancelling)
            helper.isRunning = false
            controller.tick()
        }
        check(helper.commands.last == .relaunch, "handoff uses no launch arguments")
        check(result == nil, "process launch alone cannot authorize unregister")
        controller.receive(.relaunching)
        check(result == true)
        let count = helper.commands.count
        controller.applicationWillTerminate()
        check(helper.commands.count == count, "confirmed handoff keeps relaunch helper alive")
    }
    let timeoutSuite = "HomyakHandoffAckTimeout." + UUID().uuidString
    let timeoutDefaults = try require(UserDefaults(suiteName: timeoutSuite))
    defer { timeoutDefaults.removePersistentDomain(forName: timeoutSuite) }
    let timeoutPreferences = UpdatePreferences(defaults: timeoutDefaults)
    timeoutPreferences.isEnabled = false
    var clock: TimeInterval = 0
    let timeoutHelper = HelperSpy()
    let timeoutController = UpdateController(preferences: timeoutPreferences, launcher: timeoutHelper, now: { clock }, hasOpenWindows: { false })
    timeoutHelper.handshake(with: timeoutController)
    timeoutController.start()
    var timeoutResult: Bool?
    timeoutController.prepareForLaunchChange { timeoutResult = $0 }
    var handshake = UpdateHelperHandshake(now: { clock })
    check(handshake.receive(.relaunch))
    clock = 10
    timeoutController.tick()
    check(timeoutResult == false)
    check(timeoutHelper.commands.last == .stop)
    let cancellation = try require(timeoutHelper.commands.last)
    check(handshake.cancelsRelaunch(cancellation), "lost acknowledgement disarms helper")
    check(timeoutController.prepareToTerminate() == .terminateNow)
    timeoutController.applicationWillTerminate()
    let quitting = try require(timeoutHelper.commands.last)
    check(handshake.cancelsRelaunch(quitting), "ordinary quit after timeout cannot restart host")
    check(handshake.cancelsRelaunch(.quit))
    check(!handshake.cancelsRelaunch(.ping))
    let suite = "HomyakFailedHandoff." + UUID().uuidString
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = UpdatePreferences(defaults: defaults)
    let helper = HelperSpy()
    let controller = UpdateController(preferences: preferences, launcher: helper, hasOpenWindows: { false })
    helper.handshake(with: controller)
    controller.start()
    var result: Bool?
    controller.prepareForLaunchChange { result = $0 }
    controller.receive(.cancellationFailed)
    check(result == false)
    check(controller.policy.isEnabled && preferences.isEnabled, "failed handoff restores update policy")
    let count = helper.launches
    controller.tick()
    check(helper.launches == count, "wait for actual process death before recovery")
    helper.isRunning = false
    controller.tick()
    check(helper.launches == count + 1 && helper.commands.last == .start, "failed handoff restores normal helper session")
    controller.applicationWillTerminate()
}

@MainActor func updateNowChecks() throws {
    _ = NSApplication.shared
    let suite = "local.pult.update-now.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = UpdatePreferences(defaults: defaults)
    let helper = HelperSpy()
    var blocked = false
    var requests = 0
    var terminate: () -> Void = {}
    defer { terminate = {} }
    let controller = UpdateController(preferences: preferences, launcher: helper,
        requestTermination: { requests += 1; terminate() }, now: { 1000 }, idleTime: { 0 },
        canInstallImmediately: { !blocked }, hasOpenWindows: { true })
    helper.handshake(with: controller)
    controller.start()
    preferences.installNow()
    check(!helper.commands.contains(.install), "no ready update cannot install")
    controller.receive(.ready)
    check(preferences.isReady)
    check(!helper.commands.contains(.install), "ready update still waits for idle")
    blocked = true
    preferences.installNow()
    check(!helper.commands.contains(.install), "video or screenshot blocks installation")
    blocked = false
    preferences.installNow()
    expectEqual(helper.commands.filter { $0 == .install }.count, 1)
    controller.receive(.installationRequested)
    controller.receive(.installationRequested)
    expectEqual(requests, 1)
    controller.receive(.upToDate)
    check(!preferences.isReady)
    controller.receive(.ready)
    check(!controller.policy.canInstallNow, "reset removes immediate permission from the next update")
    controller.receive(.installationRequested)
    expectEqual(requests, 1)
    preferences.installNow()
    blocked = true
    controller.receive(.installationRequested)
    expectEqual(requests, 1)
    blocked = false
    terminate = {
        blocked = true
        expectEqual(controller.prepareToTerminate(), .terminateCancel)
    }
    controller.receive(.installationRequested)
    expectEqual(requests, 2)
    blocked = false
    terminate = {
        expectEqual(controller.prepareToTerminate(), .terminateNow)
        let count = helper.commands.count
        controller.applicationWillTerminate()
        expectEqual(helper.commands.count, count)
    }
    controller.receive(.installationRequested)
    expectEqual(requests, 3)
    controller.receive(.error)
    check(!preferences.isReady)
    controller.receive(.ready)
    helper.isRunning = false
    controller.tick()
    check(!preferences.isReady, "lost helper clears ready state")
    let count = helper.commands.count
    preferences.installNow()
    expectEqual(helper.commands.count, count)
    preferences.isEnabled = false
    let disabledCount = helper.commands.count
    preferences.installNow()
    expectEqual(helper.commands.count, disabledCount)

    let policy = UpdateInstallationPolicy(now: { 1000 }, idleTime: { 0 }, hasOpenWindows: { true })
    policy.requestImmediateInstall()
    check(!policy.canInstallNow)
    policy.reset()
    policy.updateReady()
    check(!policy.canInstallNow)
    policy.requestImmediateInstall()
    check(policy.canInstallNow)
    policy.isEnabled = false
    check(!policy.canInstallNow)
    policy.isEnabled = true
    policy.reset()
    policy.updateReady()
    check(!policy.canInstallNow)
    try updateNowRecoveryChecks()
    try updateShutdownChecks()
}

@MainActor private func updateNowRecoveryChecks() throws {
    for failure in ["error", "lostHelper"] {
        let suite = "local.pult.update-now-recovery.\(UUID().uuidString)"
        let defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = UpdatePreferences(defaults: defaults)
        let helper = HelperSpy()
        var requests = 0
        let controller = UpdateController(preferences: preferences, launcher: helper,
            requestTermination: { requests += 1 }, now: { 1000 }, idleTime: { 0 },
            hasOpenWindows: { true })
        helper.handshake(with: controller)
        controller.start()
        controller.receive(.ready)
        preferences.installNow()
        expectEqual(helper.commands.filter { $0 == .install }.count, 1)
        controller.receive(.installationRequested)
        expectEqual(requests, 1)
        if failure == "error" {
            controller.receive(.error)
        } else {
            helper.isRunning = false
            controller.tick()
        }
        check(!preferences.isReady, failure)
        check(!controller.policy.canInstallNow, failure)
        helper.isRunning = false
        let launches = helper.launches
        preferences.checkForUpdates()
        expectEqual(helper.launches, launches + 1)
        check(helper.isRunning, failure)
        controller.receive(.ready)
        check(preferences.isReady, failure)
        check(!controller.policy.canInstallNow, failure)
        controller.receive(.installationRequested)
        controller.tick()
        expectEqual(helper.commands.filter { $0 == .install }.count, 1)
        expectEqual(requests, 1)
        preferences.installNow()
        expectEqual(helper.commands.filter { $0 == .install }.count, 2)
        controller.receive(.installationRequested)
        controller.receive(.installationRequested)
        expectEqual(requests, 2)
    }
}
