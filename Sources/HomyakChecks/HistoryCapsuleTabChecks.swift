import AppKit
import ClipboardModule

@MainActor func historyCapsuleTabChecks() throws {
    _ = NSApplication.shared
    func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }
    let store = try makeStore()
    let pinned = try insert(store, "Закреплённая запись", now: Date().timeIntervalSince1970)
    _ = try insert(store, "Недавняя запись", now: Date().timeIntervalSince1970)
    try store.setPinned(id: pinned, true)
    let model = HistoryModel(store: store)
    model.records = try store.list()
    let rendering = HistoryPanelRendering(model: model, visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900))
    defer { rendering.window.orderOut(nil) }
    let root = try require(rendering.window.contentView)
    let descendants = views(root)
    let bar = try require(descendants.first { $0.identifier?.rawValue == "historyTabBar" })
    let search = try require(descendants.compactMap { $0 as? NSSearchField }.first)
    let table = try require(descendants.compactMap { $0 as? NSTableView }.first)
    let recentButton = try require(descendants.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "historyTabRecent" })
    let pinnedButton = try require(descendants.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "historyTabPinned" })
    let originalRowHeight = table.rowHeight
    check(!descendants.contains { $0 is NSVisualEffectView }, "history background has no backdrop material")
    expectEqual(root.layer?.cornerRadius, 16)
    func key(_ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: rendering.window.windowNumber, context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
    }
    func snapshot(_ backdrop: NSColor = .systemPink) throws -> NSBitmapImageRep {
        let rep = try require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(root.bounds.width), pixelsHigh: Int(root.bounds.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?.retagging(with: .sRGB))
        let context = try require(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        backdrop.setFill()
        root.bounds.fill()
        root.effectiveAppearance.performAsCurrentDrawingAppearance { root.displayIgnoringOpacity(root.bounds, in: context) }
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }
    func pixel(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) -> [Int] {
        var result = [Int](repeating: 0, count: 4)
        rep.getPixel(&result, atX: x, y: y)
        return result
    }
    func buttonPatch(_ rep: NSBitmapImageRep, _ button: NSButton) -> [[Int]] {
        let frame = button.convert(button.bounds, to: root)
        let top = root.isFlipped ? frame.minY : root.bounds.maxY - frame.maxY
        return (Int(top)..<Int(top + frame.height)).flatMap { y in
            (Int(frame.minX)..<Int(frame.maxX)).map { x in pixel(rep, x, y) }
        }
    }
    for (theme, component) in [(NSAppearance.Name.aqua, 241), (.darkAqua, 36)] {
        rendering.window.appearance = NSAppearance(named: theme)
        rendering.selectTab(.recent)
        root.layoutSubtreeIfNeeded()
        check(abs(bar.convert(bar.bounds, to: root).minX - 20) < 0.5, "tab bar aligns with leading list content")
        check(root.bounds.contains(bar.frame))
        for backdrop in [NSColor.systemPink, .systemGreen] {
            let rep = try snapshot(backdrop)
            for (x, y) in [(12, 250), (Int(root.bounds.width) - 30, 250)] {
                expectEqual(pixel(rep, x, y), [component, component, component, 255])
            }
        }
        for button in [recentButton, pinnedButton] {
            expectEqual(button.font?.pointSize, 13)
            check(bar.bounds.contains(button.frame))
            button.updateTrackingAreas()
            check(button.trackingAreas.contains { $0.options.contains(.mouseEnteredAndExited) })
        }
        expectEqual(pinnedButton.attributedTitle.string, "Закреплённые 1")
        expectEqual(pinnedButton.accessibilityLabel(), "Закреплённые 1")
        let entered = try require(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: rendering.window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        let normal = buttonPatch(try snapshot(), pinnedButton)
        pinnedButton.mouseEntered(with: entered)
        let hovered = buttonPatch(try snapshot(), pinnedButton)
        check(hovered != normal, "hover visibly fills an unselected capsule")
        pinnedButton.highlight(true)
        let pressed = buttonPatch(try snapshot(), pinnedButton)
        check(pressed != hovered && pressed != normal, "press visibly strengthens the capsule fill")
        pinnedButton.highlight(false)
        pinnedButton.mouseExited(with: entered)
        expectEqual(buttonPatch(try snapshot(), pinnedButton), normal)
        for button in [recentButton, pinnedButton] {
            check(rendering.window.makeFirstResponder(search))
            let beforeFocus = buttonPatch(try snapshot(), button)
            check(rendering.window.makeFirstResponder(button))
            check(rendering.window.firstResponder === button)
            let focused = buttonPatch(try snapshot(), button)
            check(focused != beforeFocus, "keyboard focus visibly outlines the capsule")
            check(rendering.window.makeFirstResponder(search))
            expectEqual(buttonPatch(try snapshot(), button), beforeFocus)
        }
        for tab in [HistoryTab.pinned, .recent] {
            let button = tab == .recent ? recentButton : pinnedButton
            let point = NSPoint(x: button.bounds.midX, y: button.bounds.midY)
            let hit = try require(button.hitTest(button.convert(point, to: button.superview)))
            check(hit === button || hit.isDescendant(of: button), "capsule is reachable by mouse")
            button.performClick(nil)
            expectEqual(model.tab, tab)
            expectEqual(recentButton.state, tab == .recent ? .on : .off)
            expectEqual(pinnedButton.state, tab == .pinned ? .on : .off)
            expectEqual(table.rowHeight, originalRowHeight)
            check(rendering.window.firstResponder === search.currentEditor(), "mouse switching restores search focus")
            let selected = tab == .recent ? recentButton : pinnedButton
            let other = tab == .recent ? pinnedButton : recentButton
            expectEqual(selected.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, .labelColor)
            expectEqual(other.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, .secondaryLabelColor)
            expectEqual(pinnedButton.attributedTitle.attribute(.foregroundColor, at: pinnedButton.attributedTitle.length - 1, effectiveRange: nil) as? NSColor, .secondaryLabelColor)
            let textOrigins = [recentButton, pinnedButton].map { button in
                button.convert(NSPoint(x: 0, y: (button.bounds.height - button.attributedTitle.size().height) / 2), to: root).y
            }
            expectEqual(textOrigins[0], textOrigins[1])
            expectEqual(recentButton.font?.ascender, pinnedButton.font?.ascender)
            button.performClick(nil)
            check(model.tab == tab, "clicking the selected capsule keeps it selected")
            expectEqual(button.state, .on)
        }
        for flags in [NSEvent.ModifierFlags(), [.shift]] {
            let before = model.tab
            check(rendering.window.makeFirstResponder(search))
            check(rendering.handleKeyEvent(try key(flags)))
            expectEqual(model.tab, before.other)
            check(rendering.window.firstResponder === search.currentEditor())
        }
    }
    model.records = model.records.filter { !$0.pinned }
    expectEqual(pinnedButton.attributedTitle.string, "Закреплённые")
    expectEqual(pinnedButton.accessibilityLabel(), "Закреплённые")
}
