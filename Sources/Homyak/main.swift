import AppKit
import ScreenshotModule
import HomyakCore

let app = NSApplication.shared
if CommandLine.arguments.dropFirst().contains("--render-settings-frames") {
    do {
        try MainActor.assumeIsolated { try SettingsFrameRendering.run(arguments: Array(CommandLine.arguments.dropFirst())) }
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("Settings frame rendering failed: \(error)\n".utf8))
        exit(1)
    }
}
if CommandLine.arguments.dropFirst().contains("--render-screenshot-frames") {
    do {
        try MainActor.assumeIsolated { try ScreenshotFrames.run(arguments: Array(CommandLine.arguments.dropFirst())) }
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("Screenshot frame rendering failed: \(error)\n".utf8))
        exit(1)
    }
}
if CommandLine.arguments.dropFirst().contains("--render-frames") {
    do {
        try MainActor.assumeIsolated { try FrameRendering.run(arguments: Array(CommandLine.arguments.dropFirst())) }
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("Frame rendering failed: \(error)\n".utf8))
        exit(1)
    }
}
if CommandLine.arguments.contains("--login-maintenance") || CommandLine.arguments.contains("--login-refresh") {
    var finished = false
    var code: Int32 = 1
    MainActor.assumeIsolated {
        let controller = LoginLaunchController.shared
        let completion: (Bool) -> Void = { result in
            code = LoginMaintenanceExit.code(succeeded: result, agentEnabled: controller.isAgentEnabled)
            finished = true
        }
        if CommandLine.arguments.contains("--login-refresh") { controller.refreshAgentRegistration(completion: completion) }
        else { controller.performPendingChange(completion: completion) }
    }
    let deadline = Date().addingTimeInterval(20)
    while !finished && Date() < deadline { _ = RunLoop.main.run(mode: .default, before: deadline) }
    exit(code)
}
let lease: SingleInstanceLease?
do {
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    lease = try SingleInstanceLease.acquire(at: support.appendingPathComponent("Pult/process.lock"))
} catch {
    exit(AppExitPolicy.normal)
}
if let code = AppExitPolicy.duplicate(acquired: lease != nil, activate: {
    NSRunningApplication.runningApplications(withBundleIdentifier: "local.pult")
        .first { $0.processIdentifier != getpid() && !$0.isTerminated }?
        .activate(options: [])
}) { exit(code) }
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()

withExtendedLifetime(lease) { exit(AppExitPolicy.normal) }
