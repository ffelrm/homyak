import AppKit
import ClipboardModule
import HomyakCore
import HomyakSettingsUI

@MainActor func settingsReviewChecks() throws {
    _ = NSApplication.shared
    let suite = "local.pult.settings-review.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = HomyakSettings(defaults: defaults)
    let store = try makeStore()
    for index in 0..<3 { try store.saveSnippet(title: "Template \(index)", text: "Text \(index)", hotkey: nil, now: 1_800_000_000 + Double(index)) }
    let clipboard = ClipboardModule(settings: settings, store: store, observesPasteboard: false, hotkeys: HotkeyCenter(register: { _ in true }, unregister: { _ in }))
    clipboard.model.snippets = try store.snippets()
    let view = SettingsView(settings: settings, clipboard: clipboard)
    view.selectSection("clipboard")
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    let children = descendants(view)
    let table = try require(children.compactMap { $0 as? NSTableView }.first { $0.tableColumns.first?.identifier.rawValue == "snippet" })
    let remove = try require(children.compactMap { $0 as? NSButton }.first { $0.title == "Удалить" })
    table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    for remaining in [2, 1] {
        NSApp.sendAction(try require(remove.action), to: remove.target, from: remove)
        let runLoop = CFRunLoopGetCurrent()
        clipboard.model.reloadSnippets { CFRunLoopStop(runLoop) }
        CFRunLoopRun()
        check(clipboard.model.snippets.count == remaining, "delete acts on the visible selected template after reload")
        check(try store.snippets().count == remaining, "repeated template deletion reaches the store")
        check(table.selectedRow == 0, "next template remains selected")
    }
    table.deselectAll(nil)
    NSApp.sendAction(try require(remove.action), to: remove.target, from: remove)
    check(try store.snippets().count == 1, "delete without selection does nothing")

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-fixtures-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let good = folder.appendingPathComponent("Example.app")
    let noIcon = folder.appendingPathComponent("MissingIcon.app")
    for (url, id) in [(good, "test.example"), (noIcon, "test.no-icon")] {
        try FileManager.default.createDirectory(at: url.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
        let plist: [String: String] = ["CFBundleIdentifier": id, "CFBundleName": "Example", "CFBundlePackageType": "APPL", "CFBundleIconFile": "Example.icns"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: url.appendingPathComponent("Contents/Info.plist"))
    }
    let bitmap = try require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 16, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    try require(bitmap.representation(using: .png, properties: [:])).write(to: good.appendingPathComponent("Contents/Resources/Example.icns"))
    for unavailable in [folder.appendingPathComponent("Absent.app"), noIcon] {
        do {
            let fixtures = try SettingsApplication.fixtures(paths: [unavailable.path, good.path])
            check(fixtures["test.example"] != nil, "missing application or icon must not stop loading remaining frame fixtures")
        } catch { check(false, "optional application fixtures must not abort frame generation") }
    }
    view.selectSection("layout")
    let keepQuotes = try require(descendants(view).compactMap { $0 as? NSButton }.first { $0.title == "Не менять кавычки" })
    expectEqual(keepQuotes.state, .on)
    expectEqual(keepQuotes.font?.pointSize, 13)
    check(!NSFontManager.shared.traits(of: try require(keepQuotes.font)).contains(.boldFontMask))
    keepQuotes.state = .off
    NSApp.sendAction(try require(keepQuotes.action), to: keepQuotes.target, from: keepQuotes)
    check(!settings.layoutKeepQuotes)
    settings.layoutKeepQuotes = true
    expectEqual(keepQuotes.state, .on)
}
