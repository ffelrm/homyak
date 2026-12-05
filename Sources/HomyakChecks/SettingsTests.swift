import Foundation
import Carbon.HIToolbox
import HomyakCore

func settingsDefaultsAndNotification() throws {
    let suite = "local.pult.tests.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = HomyakSettings(defaults: defaults)
    let standard = KeyCombo(keyCode: UInt32(kVK_ANSI_C), carbonModifiers: UInt32(shiftKey | cmdKey))
    check(settings.clipboardHotkey == standard)
    defaults.set(try JSONEncoder().encode(KeyCombo(keyCode: UInt32(kVK_ANSI_V), carbonModifiers: UInt32(controlKey | cmdKey))), forKey: "clipboardHotkey")
    check(HomyakSettings(defaults: defaults).clipboardHotkey == standard)
    defaults.removeObject(forKey: "clipboardHotkey")
    check(settings.retentionDays == 30)
    check(settings.maxItems == 2000)
    check(settings.maxClipMegabytes == 20)
    check(settings.maxHistoryMegabytes == 1024)
    check(settings.recordingPaused == false)
    check(settings.layoutKeepQuotes)
    check(settings.excludedBundleIDs.count == 6)
    let notifications = NotificationCount()
    let observer = NotificationCenter.default.addObserver(forName: .homyakSettingsDidChange, object: settings, queue: nil) { _ in notifications.increment() }
    defer { NotificationCenter.default.removeObserver(observer) }
    let combo = KeyCombo(keyCode: UInt32(kVK_ANSI_C), carbonModifiers: UInt32(optionKey | cmdKey))
    settings.clipboardHotkey = combo
    check(settings.clipboardHotkey == combo)
    check(HomyakSettings(defaults: defaults).clipboardHotkey == combo)
    check(notifications.value == 1)
    settings.recordingPaused = true
    check(settings.recordingPaused)
    check(notifications.value == 2)
    check(settings.screenshotDimLevel == 0.7)
    settings.screenshotDimLevel = 0.83
    check(HomyakSettings(defaults: defaults).screenshotDimLevel == 0.83)
    check(notifications.value == 3)
    for (input, expected) in [(1.0, 0.9), (-1.0, 0.0), (Double.nan, 0.7), (Double.infinity, 0.7)] {
        settings.screenshotDimLevel = input
        check(HomyakSettings(defaults: defaults).screenshotDimLevel == expected)
        defaults.set(input, forKey: "screenshotDimLevel")
        check(settings.screenshotDimLevel == expected)
    }
    settings.retentionDays = 90
    settings.maxItems = 3100
    settings.maxClipMegabytes = 64
    settings.maxHistoryMegabytes = 2048
    settings.excludedBundleIDs = ["test.clip", "test.clip"]
    settings.layoutAutoSwitch = false
    settings.layoutKeepQuotes = false
    settings.layoutExcludedBundleIDs = ["test.layout"]
    let restored = HomyakSettings(defaults: defaults)
    check(restored.retentionDays == 90 && restored.maxItems == 3100)
    check(restored.maxClipMegabytes == 64 && restored.maxHistoryMegabytes == 2048)
    check(restored.excludedBundleIDs == ["test.clip"] && restored.recordingPaused)
    check(!restored.layoutAutoSwitch && restored.layoutExcludedBundleIDs == ["test.layout"])
    check(!restored.layoutKeepQuotes)
}

private final class NotificationCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    func increment() { lock.lock(); defer { lock.unlock() }; count += 1 }
}

func hotkeyConflictChecks() throws {
    let suite = "local.pult.tests.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = HomyakSettings(defaults: defaults)
    let history = settings.clipboardHotkey
    let screenshot = settings.screenshotHotkey
    let layoutCase = settings.layoutCaseHotkey
    check(settings.hotkeyOwner(of: history, excluding: "") == "Окно истории")
    check(settings.hotkeyOwner(of: history, excluding: "clipboardHotkey") == nil)
    settings.screenshotHotkey = history
    check(settings.screenshotHotkey == screenshot)
    settings.layoutCaseHotkey = screenshot
    check(settings.layoutCaseHotkey == layoutCase)
    settings.clipboardHotkey = layoutCase
    check(settings.clipboardHotkey == history)
    let free = KeyCombo(keyCode: UInt32(kVK_ANSI_9), carbonModifiers: UInt32(shiftKey | cmdKey))
    settings.screenshotHotkey = free
    check(settings.screenshotHotkey == free)
    check(settings.hotkeyOwner(of: free, excluding: "") == "Снимок области")
}
