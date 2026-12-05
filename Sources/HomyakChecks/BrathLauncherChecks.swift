import AppKit
import HomyakSettingsUI
import HomyakCore
import BrathApp

@MainActor final class BrathHelperSpy: BrathHelperLaunching {
    var didTerminate: (() -> Void)?
    var launches = 0
    var pending: ((Bool) -> Void)?
    func launch(completion: @escaping (Bool) -> Void) {
        launches += 1
        pending = completion
    }
    func complete(_ success: Bool) {
        let callback = pending
        pending = nil
        callback?(success)
    }
}

@MainActor func brathLauncherChecks() throws {
    var launches = 0
    var clock: TimeInterval = 0
    var quits = 0
    let launcher = BrathLauncher(enabled: true, now: { clock }, launch: { launches += 1 }, quit: { quits += 1 })
    launcher.start()
    launcher.start()
    expectEqual(launches, 1)
    for _ in 0..<5 { launcher.helperTerminated() }
    expectEqual(launches, 4)
    clock = 3599
    launcher.helperTerminated()
    expectEqual(launches, 4)
    clock = 3601
    launcher.helperTerminated()
    expectEqual(launches, 5)
    launcher.stop()
    expectEqual(quits, 1)
    launcher.helperTerminated()
    expectEqual(launches, 5)

    var windowLaunches = 0
    clock = 0
    let window = BrathLauncher(enabled: true, now: { clock }, launch: { windowLaunches += 1 }, quit: {})
    window.start()
    for time in [100.0, 1100, 2100, 3699] {
        clock = time
        window.helperTerminated()
    }
    expectEqual(windowLaunches, 4)
    clock = 3700
    window.helperTerminated()
    expectEqual(windowLaunches, 5)
    clock = 3701
    window.helperTerminated()
    expectEqual(windowLaunches, 5)

    let suite = "local.pult.checks.brath-launcher.\(UUID())"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = BrathPreferences(defaults: defaults)
    check(preferences.isEnabled, "Brath включён по умолчанию")
    preferences.isEnabled = true
    check(defaults.bool(forKey: "brathEnabled"))
    check(BrathPreferences(defaults: defaults).isEnabled, "включение сохранено")
    preferences.isEnabled = false
    check(!defaults.bool(forKey: "brathEnabled"))
    check(!BrathPreferences(defaults: defaults).isEnabled, "выбор сохранён")
    var disabledLaunches = 0
    var disabledQuits = 0
    let disabled = BrathLauncher(enabled: false, now: { clock }, launch: { disabledLaunches += 1 }, quit: { disabledQuits += 1 })
    disabled.start()
    disabled.helperTerminated()
    expectEqual(disabledLaunches, 0)
    disabled.setEnabled(true)
    expectEqual(disabledLaunches, 1)
    disabled.setEnabled(false)
    expectEqual(disabledQuits, 1)
    disabled.helperTerminated()
    expectEqual(disabledLaunches, 1)

    let helper = BrathHelperSpy()
    var pendingQuits = 0
    let pending = BrathLauncher(enabled: true, quit: { pendingQuits += 1 }, helper: helper)
    pending.start()
    pending.start()
    expectEqual(helper.launches, 1)
    pending.setEnabled(false)
    expectEqual(pendingQuits, 1)
    pending.setEnabled(true)
    helper.complete(true)
    expectEqual(pendingQuits, 2)
    expectEqual(helper.launches, 1)
    helper.didTerminate?()
    expectEqual(helper.launches, 2)
    helper.complete(true)
    pending.stop()
    helper.didTerminate?()
    expectEqual(helper.launches, 2)

    let brokenHelper = BrathHelperSpy()
    let broken = BrathLauncher(enabled: true, now: { clock }, quit: {}, helper: brokenHelper)
    broken.start()
    for _ in 0..<8 { brokenHelper.complete(false) }
    expectEqual(brokenHelper.launches, 4)

    let heldHelper = BrathHelperSpy()
    var heldQuits = 0
    let held = BrathLauncher(enabled: true, now: { clock }, quit: { heldQuits += 1 }, helper: heldHelper)
    held.start()
    heldHelper.complete(true)
    held.holdLaunches()
    held.releaseLaunches()
    expectEqual(heldHelper.launches, 1)
    expectEqual(heldQuits, 0)
    held.holdLaunches()
    held.holdLaunches()
    heldHelper.didTerminate?()
    expectEqual(heldHelper.launches, 1)
    held.releaseLaunches()
    expectEqual(heldHelper.launches, 1)
    held.releaseLaunches()
    expectEqual(heldHelper.launches, 2)
    held.releaseLaunches()
    expectEqual(heldHelper.launches, 2)
    heldHelper.complete(true)
    for _ in 0..<2 {
        held.holdLaunches()
        heldHelper.didTerminate?()
        held.releaseLaunches()
        heldHelper.complete(true)
    }
    expectEqual(heldHelper.launches, 4)
    held.holdLaunches()
    heldHelper.didTerminate?()
    held.releaseLaunches()
    expectEqual(heldHelper.launches, 4)
    clock += 3601
    held.holdLaunches()
    held.releaseLaunches()
    expectEqual(heldHelper.launches, 5)

    let enabledHelper = BrathHelperSpy()
    let enabledHeld = BrathLauncher(enabled: false, quit: {}, helper: enabledHelper)
    enabledHeld.holdLaunches()
    enabledHeld.setEnabled(true)
    enabledHeld.start()
    expectEqual(enabledHelper.launches, 0)
    enabledHeld.releaseLaunches()
    expectEqual(enabledHelper.launches, 1)
    enabledHelper.complete(true)

    let disabledHelper = BrathHelperSpy()
    let disabledHeld = BrathLauncher(enabled: false, quit: {}, helper: disabledHelper)
    disabledHeld.holdLaunches()
    disabledHeld.setEnabled(true)
    disabledHeld.setEnabled(false)
    disabledHeld.releaseLaunches()
    expectEqual(disabledHelper.launches, 0)
    enabledHeld.holdLaunches()
    enabledHelper.didTerminate?()
    enabledHeld.setEnabled(false)
    enabledHeld.releaseLaunches()
    expectEqual(enabledHelper.launches, 1)

    let launchingHelper = BrathHelperSpy()
    let launchingHeld = BrathLauncher(enabled: true, quit: {}, helper: launchingHelper)
    launchingHeld.start()
    launchingHeld.holdLaunches()
    launchingHeld.releaseLaunches()
    expectEqual(launchingHelper.launches, 1)
    launchingHelper.complete(true)
    expectEqual(launchingHelper.launches, 1)
    launchingHeld.holdLaunches()
    launchingHeld.releaseLaunches()
    expectEqual(launchingHelper.launches, 1)

    let rejectedHelper = BrathHelperSpy()
    let rejected = BrathLauncher(enabled: true, quit: {}, helper: rejectedHelper)
    rejected.holdLaunches()
    rejected.start()
    expectEqual(rejectedHelper.launches, 0)
    rejected.releaseLaunches()
    expectEqual(rejectedHelper.launches, 1)

    _ = NSApplication.shared
    let view = SettingsView(settings: HomyakSettings(defaults: defaults), clipboard: nil,
                            permissionState: { SettingsPermissionState(screenCapture: false, inputMonitoring: false, accessibility: false) },
                            brathPreferences: preferences)
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    let checkbox = try require(descendants(view).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "brathEnabled" })
    expectEqual(checkbox.title, "Brath")
    expectEqual(checkbox.state, .off)
    checkbox.state = .on
    NSApp.sendAction(try require(checkbox.action), to: checkbox.target, from: checkbox)
    check(preferences.isEnabled && defaults.bool(forKey: "brathEnabled"))
    preferences.isEnabled = false
    expectEqual(checkbox.state, .off)

    clock = 0
    var host = false
    var exits = 0
    let watch = HostWatch(now: { clock }, hostRunning: { host }, quit: { exits += 1 })
    watch.checkHost()
    clock = 9.9
    watch.checkHost()
    expectEqual(exits, 0)
    host = true
    watch.checkHost()
    clock = 50
    host = false
    watch.checkHost()
    clock = 59.9
    watch.checkHost()
    expectEqual(exits, 0)
    clock = 60
    watch.checkHost()
    watch.checkHost()
    expectEqual(exits, 1)

    clock = 0
    exits = 0
    let orphan = HostWatch(now: { clock }, hostRunning: { false }, quit: { exits += 1 })
    orphan.checkHost()
    clock = 10
    orphan.checkHost()
    expectEqual(exits, 1)
}
