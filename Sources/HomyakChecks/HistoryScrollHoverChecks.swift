import AppKit
import ClipboardModule

@MainActor func historyScrollHoverChecks() throws {
    let store = try makeStore()
    let now = Date().timeIntervalSince1970
    for index in 0..<50 { _ = try insert(store, "Hover fixture \(index)", now: now + Double(index)) }
    let model = HistoryModel(store: store)
    model.records = try store.list()
    let rendering = HistoryPanelRendering(model: model, visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900))
    defer { rendering.window.orderOut(nil) }
    func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }
    let root = try require(rendering.window.contentView)
    let table = try require(views(root).compactMap { $0 as? NSTableView }.first)
    let scroll = try require(table.enclosingScrollView)
    let clip = scroll.contentView
    var cursor: NSPoint?
    rendering.setPointerLocationProvider { cursor }
    let moved = try require(NSEvent.mouseEvent(with: .mouseMoved, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: rendering.window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
    func movePointer(_ location: NSPoint?) {
        cursor = location
        table.mouseMoved(with: moved)
    }
    func layout() { root.layoutSubtreeIfNeeded(); table.layoutSubtreeIfNeeded() }
    func button(_ row: NSTableRowView, _ identifier: String = "historyDelete") throws -> NSButton {
        try require(views(row).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == identifier })
    }
    func actionRows() throws -> [Int] {
        var result: [Int] = []
        var available: [(NSTableRowView, Int)] = []
        table.enumerateAvailableRowViews { available.append(($0, $1)) }
        for (row, index) in available where index >= 0 {
            if try !button(row).isHidden { result.append(index) }
        }
        return result.sorted()
    }
    func scrollTo(_ y: CGFloat) {
        clip.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(clip)
        layout()
    }
    func entered(_ view: NSView) throws {
        let event = try require(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: rendering.window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        view.mouseEntered(with: event)
    }
    func image(_ button: NSButton) throws -> Data {
        let rep = try require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(button.bounds.width), pixelsHigh: Int(button.bounds.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try require(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        button.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            button.bounds.fill()
            button.draw(button.bounds)
        }
        NSGraphicsContext.restoreGraphicsState()
        return try require(rep.representation(using: .png, properties: [:]))
    }
    layout()
    table.deselectAll(nil)
    let pointer = table.convert(NSPoint(x: 60, y: 65), to: nil)
    movePointer(pointer)
    let firstIndex = table.row(at: table.convert(pointer, from: nil))
    let firstRow = try require(table.rowView(atRow: firstIndex, makeIfNecessary: true))
    try entered(firstRow)
    expectEqual(try actionRows(), [firstIndex])
    for offset in [CGFloat(40), 120, 245, 480, 720] {
        scrollTo(offset)
        let index = table.row(at: table.convert(pointer, from: nil))
        try entered(try require(table.rowView(atRow: index, makeIfNecessary: true)))
        expectEqual(try actionRows(), [index])
    }
    cursor = NSPoint(x: -100, y: -100)
    scrollTo(800)
    expectEqual(try actionRows(), [])
    cursor = nil
    scrollTo(840)
    expectEqual(try actionRows(), [])
    cursor = pointer
    rendering.setPointerLocationProvider({ cursor }, active: false)
    scrollTo(880)
    expectEqual(try actionRows(), [])
    rendering.setPointerLocationProvider { cursor }
    movePointer(pointer)
    movePointer(nil)
    table.reloadData()
    layout()
    table.deselectAll(nil)
    expectEqual(try actionRows(), [])
    movePointer(pointer)
    expectEqual(try actionRows(), [table.row(at: table.convert(pointer, from: nil))])
    movePointer(nil)
    table.scrollRowToVisible(0)
    layout()
    movePointer(pointer)
    table.selectRowIndexes(IndexSet(integer: 45), byExtendingSelection: false)
    table.scrollRowToVisible(45)
    layout()
    let afterProgrammaticScroll = table.row(at: table.convert(pointer, from: nil))
    expectEqual(try actionRows(), Array(Set([45, afterProgrammaticScroll])).sorted())
    movePointer(nil)
    expectEqual(try actionRows(), [45])
    expectEqual(table.selectedRowIndexes, IndexSet(integer: 45))
    for (name, dark) in [(NSAppearance.Name.aqua, false), (.darkAqua, true)] {
        rendering.window.appearance = NSAppearance(named: name)
        let selected = try require(table.rowView(atRow: 45, makeIfNecessary: true))
        let title = try require(views(selected).compactMap { $0 as? NSTextField }.first { $0.identifier?.rawValue == "historyTitle" })
        let expected = HistoryRowPalette.colors(dark: dark, selected: true, active: true, hovered: false)
        expectEqual(title.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, expected.text)
    }
    table.deselectAll(nil)
    movePointer(pointer)
    let removalIndex = table.row(at: table.convert(pointer, from: nil))
    let removalRow = try require(table.rowView(atRow: removalIndex, makeIfNecessary: true))
    try entered(removalRow)
    table.delegate?.tableView?(table, didRemove: removalRow, forRow: removalIndex)
    check(try button(removalRow).isHidden, "removal resets a hovered view")
    movePointer(nil)
    table.delegate?.tableView?(table, didAdd: removalRow, forRow: removalIndex)
    check(try button(removalRow).isHidden, "reattaching a row cannot bring hover back outside the list")

    let pendingID = try require(model.records.first?.id)
    for record in model.records { try store.setPinned(id: record.id, true) }
    model.records = try store.list()
    rendering.resetForOpening()
    rendering.selectTab(.pinned)
    rendering.select(ids: [pendingID])
    layout()
    let pinnedRow = try require(table.rowView(atRow: 0, makeIfNecessary: true))
    let pin = try button(pinnedRow, "historyPin")
    check(NSApp.sendAction(try require(pin.action), to: pin.target, from: pin))
    let deadline = Date().addingTimeInterval(3)
    while model.records.first(where: { $0.id == pendingID })?.pinned != false, Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    expectEqual(model.records.first { $0.id == pendingID }?.pinned, false)
    layout()
    table.deselectAll(nil)
    for theme in [NSAppearance.Name.aqua, .darkAqua] {
        rendering.window.appearance = NSAppearance(named: theme)
        movePointer(nil)
        scrollTo(0)
        let restoreRow = try require(table.rowView(atRow: 0, makeIfNecessary: true))
        let restore = try button(restoreRow, "restorePin")
        check(!restore.isHidden)
        let normal = try image(restore)
        let buttonPoint = restore.convert(NSPoint(x: restore.bounds.midX, y: restore.bounds.midY), to: nil)
        movePointer(buttonPoint)
        try entered(restore)
        check(try image(restore) != normal, "restore button keeps its own hover fill")
        scrollTo(40)
        expectEqual(try image(restore), normal)
        movePointer(nil)
        scrollTo(0)
        expectEqual(try image(restore), normal)
    }
}
