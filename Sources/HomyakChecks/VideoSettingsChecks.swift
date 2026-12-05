import Foundation
import Carbon.HIToolbox
import HomyakCore

@MainActor func videoSettingsChecks() throws {
    try videoDirectoryChecks()
    let suite = "local.pult.video-settings.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let s = HomyakSettings(defaults: defaults)
    expectEqual(try s.videoDirectory.lastPathComponent, "Downloads")
    check(!(try s.videoDirectory.path.contains("/Containers/")))
    defaults.set(Data([0, 1, 2]), forKey: "videoDirectoryBookmark")
    expectEqual(try s.videoDirectory, try HomyakSettings.downloadsDirectory)
    check(defaults.data(forKey: "videoDirectoryBookmark") == nil)
    let chosen = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: chosen) }
    do {
        try s.selectVideoDirectory(chosen)
        expectEqual(try s.videoDirectory.resolvingSymlinksInPath(), chosen.resolvingSymlinksInPath())
        expectEqual(try HomyakSettings(defaults: defaults).videoDirectory.resolvingSymlinksInPath(), chosen.resolvingSymlinksInPath())
        try FileManager.default.removeItem(at: chosen)
        expectEqual(try s.videoDirectory, try HomyakSettings.downloadsDirectory)
    } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == 256 {
        print("SKIP VideoSettings scoped bookmark: ScopedBookmarksAgent недоступен: \(error.code)")
    }
    let cmdShift7 = KeyCombo(keyCode: UInt32(kVK_ANSI_7), carbonModifiers: UInt32(shiftKey | cmdKey))
    expectEqual(s.videoHotkey, cmdShift7)
    s.videoHotkey = s.screenshotHotkey
    expectEqual(s.videoHotkey, cmdShift7)
    expectEqual(s.hotkeyOwner(of: cmdShift7, excluding: "screenshotHotkey"), "Запись видео")
    let before = s.screenshotHotkey
    s.screenshotHotkey = cmdShift7
    expectEqual(s.screenshotHotkey, before)
    for occupied in [s.clipboardHotkey, s.layoutCaseHotkey] {
        s.videoHotkey = occupied
        expectEqual(s.videoHotkey, cmdShift7)
    }
    let clipboardBefore = s.clipboardHotkey
    let layoutBefore = s.layoutCaseHotkey
    s.clipboardHotkey = cmdShift7
    s.layoutCaseHotkey = cmdShift7
    expectEqual(s.clipboardHotkey, clipboardBefore)
    expectEqual(s.layoutCaseHotkey, layoutBefore)
    s.videoHotkey = cmdShift7
    check(defaults.data(forKey: "videoHotkey") == nil)
    let free = KeyCombo(keyCode: UInt32(kVK_ANSI_8), carbonModifiers: UInt32(shiftKey | cmdKey))
    s.videoHotkey = free
    expectEqual(s.videoHotkey, free)
    expectEqual(HomyakSettings(defaults: defaults).videoHotkey, free)
    expectEqual(s.hotkeyOwner(of: free, excluding: "videoHotkey"), nil)
    expectEqual(s.hotkeyOwner(of: cmdShift7, excluding: "screenshotHotkey"), nil)
    s.screenshotHotkey = cmdShift7
    expectEqual(s.screenshotHotkey, cmdShift7)
}
