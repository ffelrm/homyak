import AppKit
import Carbon.HIToolbox
import ScreenshotModule
import HomyakCore

@MainActor func screenshotToolbarAndHistoryChecks(image: CGImage) throws {
    for theme: NSAppearance.Name in [.aqua, .darkAqua] {
        let appearance = try require(NSAppearance(named: theme))
        let icon = ScreenshotIcons.blur()
        check(icon.isTemplate)
        expectEqual(icon.size, CGSize(width: 18, height: 18))
        let rep = try require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 36, pixelsHigh: 36, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = icon.size
        let context = try require(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        appearance.performAsCurrentDrawingAppearance { icon.draw(in: CGRect(origin: .zero, size: icon.size)) }
        NSGraphicsContext.restoreGraphicsState()
        var opaque = 0, soft = 0, letter = 0, circle = 0
        for y in 0..<36 {
            for x in 0..<36 {
                let alpha = try require(rep.colorAt(x: x, y: y)).alphaComponent
                if alpha > 0.9 { opaque += 1 }
                if alpha > 0.05 && alpha < 0.9 { soft += 1 }
                if x < 15 && alpha > 0.5 { letter += 1 }
                if x > 22 && alpha > 0.05 { circle += 1 }
            }
        }
        check(opaque > 40 && soft > 40 && letter > 20 && circle > 20, "blur template contains a letter and soft circle in both appearances")
        let small = try require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        small.size = CGSize(width: 16, height: 16)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = try require(NSGraphicsContext(bitmapImageRep: small))
        appearance.performAsCurrentDrawingAppearance { icon.draw(in: CGRect(x: 0, y: 0, width: 16, height: 16)) }
        NSGraphicsContext.restoreGraphicsState()
        var core: [CGFloat] = []
        for y in 21...23 {
            for x in 21...23 { core.append(try require(small.colorAt(x: x, y: y)).alphaComponent) }
        }
        check(try require(core.min()) > 0.3 && require(core.max()) < 0.8, "blur center is a translucent matte spot at sixteen points")
        check(try require(core.max()) - require(core.min()) < 0.12, "blur center is smooth without dots or checkerboard")
    }

    let scope = ShotCaptureScope(overlayWindowIDs: [901, 902])
    check(scope.excludes(windowID: 901))
    check(!scope.excludes(windowID: 301), "own history window remains in capture")
    check(!scope.excludes(windowID: 302), "own context menu remains in capture")
    check(!ShotCaptureScope().excludes(windowID: 301))
    check(HotkeyCenter.eventTarget == GetEventDispatcherTarget(), "hotkeys go to the dispatcher before focused windows and menu tracking")
    let hotkeys = HotkeyCenter(register: { _ in true }, unregister: { _ in })
    let shotCombo = KeyCombo(keyCode: 22, carbonModifiers: UInt32(cmdKey | shiftKey))
    let historyCombo = KeyCombo(keyCode: 8, carbonModifiers: UInt32(cmdKey | shiftKey))
    var historyOpen = false, shots = 0
    check(hotkeys.register(id: "history", combo: historyCombo) { historyOpen.toggle() })
    check(hotkeys.register(id: "screenshot", combo: shotCombo) { if historyOpen { shots += 1 } })
    check(hotkeys.dispatch(combo: historyCombo))
    check(hotkeys.dispatch(combo: shotCombo))
    expectEqual(shots, 1); check(historyOpen)
    hotkeys.unregister(id: "screenshot")
    check(!hotkeys.dispatch(combo: shotCombo)); expectEqual(shots, 1)

    let notifications = NotificationCenter()
    var events: [String] = []
    let names = ["local.pult.screenshotWillBegin", "local.pult.screenshotDidEnd", "local.pult.openSettings"]
    let observers = names.map { name in
        notifications.addObserver(forName: Notification.Name(name), object: nil, queue: nil) { _ in events.append(name) }
    }
    defer { observers.forEach(notifications.removeObserver) }
    var writes = 0, copied = false, succeeds = true
    let session = ShotSession(prepare: { Data([1]) }, copy: { _, transient in
        check(!transient)
        writes += 1; events.append("copy"); copied = succeeds; return succeeds
    }, changeCount: { writes }, contains: { _ in copied }, notifications: notifications)
    session.onClose = { _ in events.append("close") }
    let captureID = session.startCapture()
    expectEqual(session.startCapture(), captureID)
    check(session.completeCapture(captureID))
    session.begin(); session.selected()
    let editor = ShotEditorView(image: image, size: CGSize(width: 720, height: 300), scale: 1, state: ShotState(selection: CGRect(x: 50, y: 150, width: 620, height: 100)))
    editor.onFinish = { _ = session.finish(reason: $0) }
    let toolbar = try require(editor.subviews.first { $0 is NSVisualEffectView })
    let buttons = toolbar.subviews.compactMap { $0 as? NSButton }
    let gear = try require(buttons.first { $0.toolTip == "Настройки" })
    check(gear.image != nil)
    let blur = try require(buttons.first { $0.toolTip == "Размытие — скрыть текст" })
    check(try require(blur.image).isTemplate)
    let tools = buttons.filter { ShotTool.allCases.map(\.title).contains($0.title) }
    expectEqual(tools.map(\.title), [ShotTool.crop, .rectangle, .arrow, .text, .blur, .marker, .pencil, .number].map(\.title))
    expectEqual(ShotTool.marker.symbol, "highlighter")
    expectEqual(ShotTool.pencil.symbol, "pencil")
    check(tools.first { $0.tag == ShotTool.marker.rawValue }?.image != nil)
    let copyButton = try require(buttons.first { $0.title == "Скопировать ⌃C" })
    let saveButton = try require(buttons.first { $0.title == "Сохранить ⌃S" })
    expectEqual(toolbar.bounds.size.height, 96)
    check(!toolbar.subviews.contains { $0 is NSTextField }, "copy action replaces the hint row")
    for (index, control) in toolbar.subviews.enumerated() {
        check(toolbar.bounds.insetBy(dx: 8, dy: 8).contains(control.frame), "toolbar controls stay inside eight point margins")
        check([CGFloat(24), 72].contains(control.frame.midY), "toolbar controls align with the two rows")
        for other in toolbar.subviews.dropFirst(index + 1) { check(!control.frame.intersects(other.frame), "toolbar controls never overlap") }
    }
    for button in tools {
        check(button.frame.width >= 32 && button.frame.height >= 32)
        check(!(button.toolTip ?? "").isEmpty)
    }
    expectEqual(tools.filter { $0.state == .on }.map(\.tag), [ShotTool.crop.rawValue])
    blur.performClick(nil)
    expectEqual(editor.tool, .blur)
    expectEqual(tools.filter { $0.state == .on }.map(\.tag), [ShotTool.blur.rawValue])
    let colors = buttons.filter { $0.action == NSSelectorFromString("chooseColor:") }
    expectEqual(colors.count, 6)
    for color in colors { expectEqual(color.frame.size, CGSize(width: 32, height: 32)) }
    let widths = try require(toolbar.subviews.compactMap { $0 as? NSSegmentedControl }.first)
    let undo = try require(buttons.first { $0.title == "Отменить" })
    let redo = try require(buttons.first { $0.title == "Повторить" })
    let separators = toolbar.subviews.filter { !($0 is NSControl) }.sorted { $0.frame.minX < $1.frame.minX }
    expectEqual(separators.count, 4)
    for (separator, left, right) in [(separators[0], tools[0].frame, tools[1].frame), (separators[1], try require(colors.last).frame, widths.frame), (separators[2], tools[7].frame, undo.frame), (separators[3], redo.frame, gear.frame)] {
        expectEqual(separator.frame.width, CGFloat(1))
        expectEqual(separator.frame.minX - left.maxX, CGFloat(8))
        expectEqual(right.minX - separator.frame.maxX, CGFloat(8))
    }
    check(separators.allSatisfy { $0.frame.height == 18 })
    expectEqual(separators[3].frame.midY, saveButton.frame.midY)
    expectEqual(widths.frame.maxX, redo.frame.maxX)
    expectEqual(tools[0].frame.minX, colors[0].frame.minX)
    expectEqual(gear.frame.midY, saveButton.frame.midY)
    expectEqual(copyButton.frame.minX - gear.frame.maxX, CGFloat(8))
    expectEqual(saveButton.frame.midY, CGFloat(72))
    expectEqual(copyButton.frame.midY, CGFloat(24))
    expectEqual(copyButton.frame.size, saveButton.frame.size)
    expectEqual(copyButton.frame.minX, saveButton.frame.minX)
    expectEqual(copyButton.frame.maxX, saveButton.frame.maxX)
    check(saveButton.isBordered)
    expectEqual(saveButton.bezelStyle, .regularSquare)
    expectEqual(copyButton.frame.height, 26)
    expectEqual(copyButton.font, NSFont.systemFont(ofSize: 13))
    expectEqual(widths.font, NSFont.systemFont(ofSize: 13))
    for index in 0..<widths.segmentCount {
        let text = (widths.label(forSegment: index) ?? "") as NSString
        let textWidth = text.size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width
        check(widths.width(forSegment: index) - 2 - textWidth >= 16, "thickness labels have eight point inner horizontal padding")
    }
    let drawingTools: Set<ShotTool> = [.rectangle, .arrow, .text, .marker, .pencil, .number]
    for tool in ShotTool.allCases {
        editor.tool = tool
        let enabled = drawingTools.contains(tool)
        check(colors.allSatisfy { $0.isEnabled == enabled })
        expectEqual(widths.isEnabled, enabled)
        expectEqual(colors.filter { $0.state == .on }.count, enabled ? 1 : 0)
        expectEqual(widths.selectedSegment, enabled ? 1 : -1)
    }
    editor.tool = .blur
    colors[1].performClick(nil)
    editor.tool = .rectangle
    expectEqual(colors.filter { $0.state == .on }.map(\.tag), [0])
    editor.tool = .text
    editor.beginText(at: CGPoint(x: 55, y: 160), value: "width change")
    colors[3].performClick(nil)
    editor.beginText(at: CGPoint(x: 55, y: 160), value: "pending width change")
    widths.selectedSegment = 2
    check(NSApp.sendAction(try require(widths.action), to: widths.target, from: widths))
    editor.tool = .crop
    widths.selectedSegment = 0
    check(NSApp.sendAction(try require(widths.action), to: widths.target, from: widths))
    editor.tool = .text
    expectEqual(widths.selectedSegment, 2)
    expectEqual(colors.filter { $0.state == .on }.map(\.tag), [3])
    expectEqual(widths.toolTip, "Размер текста")
    colors[0].performClick(nil)
    widths.selectedSegment = 1
    check(NSApp.sendAction(try require(widths.action), to: widths.target, from: widths))
    for theme: NSAppearance.Name in [.aqua, .darkAqua] {
        let appearance = try require(NSAppearance(named: theme))
        appearance.performAsCurrentDrawingAppearance {
            let light = ShotToolbarStyle.luminance(ShotToolbarStyle.thicknessForeground)
            let dark = ShotToolbarStyle.luminance(ShotToolbarStyle.thicknessBackground)
            let contrast = (max(light, dark) + 0.05) / (min(light, dark) + 0.05)
            check(contrast >= 4.5, "selected thickness text meets WCAG contrast in both themes")
        }
        editor.appearance = appearance
        editor.tool = .rectangle
        for button in [tools[0]] + colors {
            check(!button.isBordered)
            let idleRep = try require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = try require(NSGraphicsContext(bitmapImageRep: idleRep))
            appearance.performAsCurrentDrawingAppearance { button.draw(button.bounds) }
            NSGraphicsContext.restoreGraphicsState()
            check(try require(idleRep.colorAt(x: 1, y: 16)).alphaComponent < 0.01, "idle tools and swatches have no permanent tile")
        }
        func captureToolbar() throws -> NSBitmapImageRep {
            let rep = try require(toolbar.bitmapImageRepForCachingDisplay(in: toolbar.bounds))
            appearance.performAsCurrentDrawingAppearance { toolbar.cacheDisplay(in: toolbar.bounds, to: rep) }
            return rep
        }
        var rep = try captureToolbar()
        func color(_ point: CGPoint) throws -> NSColor {
            try require(rep.colorAt(x: Int(point.x * CGFloat(rep.pixelsWide) / toolbar.bounds.width), y: Int((toolbar.bounds.height - point.y) * CGFloat(rep.pixelsHigh) / toolbar.bounds.height))?.usingColorSpace(.sRGB))
        }
        func contrast(_ first: NSColor, _ second: NSColor) -> CGFloat {
            let a = ShotToolbarStyle.luminance(first), b = ShotToolbarStyle.luminance(second)
            return (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }
        for button in colors {
            let panel = try color(CGPoint(x: button.frame.midX, y: button.frame.midY + 15))
            let edges = try stride(from: CGFloat(7), through: 8, by: 0.25).map { offset in
                contrast(try color(CGPoint(x: button.frame.midX, y: button.frame.midY + offset)), panel)
            }
            check(try require(edges.max()) >= 3, "each swatch border contrasts with rendered panel in both themes")
            if button.state == .on {
                let ring = try stride(from: CGFloat(12), through: 13, by: 0.25).map { offset in
                    contrast(try color(CGPoint(x: button.frame.midX, y: button.frame.midY + offset)), panel)
                }
                check(try require(ring.max()) >= 3, "selected color ring outline contrasts with rendered panel in both themes")
            }
        }
        let activeColors = try colors.map { try color(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
        for tool: ShotTool in [.crop, .blur] {
            editor.tool = tool
            rep = try captureToolbar()
            for (index, button) in colors.enumerated() {
                let panel = try color(CGPoint(x: button.frame.midX, y: button.frame.midY + 15))
                let ring = try color(CGPoint(x: button.frame.midX, y: button.frame.midY + 12.5))
                check(contrast(ring, panel) <= 1.05, "inapplicable colors have no selection ring")
                let disabled = try color(CGPoint(x: button.frame.midX, y: button.frame.midY))
                func distance(_ value: NSColor) -> CGFloat {
                    abs(value.redComponent - panel.redComponent) + abs(value.greenComponent - panel.greenComponent) + abs(value.blueComponent - panel.blueComponent)
                }
                check(distance(disabled) < distance(activeColors[index]), "inapplicable color swatches are visibly dimmed")
            }
        }
        if theme == .aqua {
            let panel = ShotToolbarStyle.luminance(try color(CGPoint(x: gear.frame.minX + 2, y: gear.frame.midY)))
            for control in [undo, redo, widths] as [NSControl] {
                let enabled = control.isEnabled
                control.isEnabled = false
                rep = try captureToolbar()
                var lowest = panel, highest = panel
                for y in Int(control.frame.minY + 4)..<Int(control.frame.maxY - 4) {
                    for x in Int(control.frame.minX + 4)..<Int(control.frame.maxX - 4) {
                        let value = ShotToolbarStyle.luminance(try color(CGPoint(x: x, y: y)))
                        lowest = min(lowest, value); highest = max(highest, value)
                    }
                }
                check(lowest < panel - 0.015 && highest < panel + 0.02, "disabled controls darken the light panel without bright glyphs")
                control.isEnabled = enabled
            }
            let separator = try color(CGPoint(x: separators[3].frame.midX, y: separators[3].frame.midY))
            check(ShotToolbarStyle.luminance(separator) < panel, "light separators recede without a white line")
            rep = try captureToolbar()
        }
        for button in [saveButton, copyButton] {
            let panel = try color(CGPoint(x: button.frame.minX - 2, y: button.frame.midY))
            for point in [CGPoint(x: button.frame.minX + 1, y: button.frame.midY), CGPoint(x: button.frame.maxX - 2, y: button.frame.midY), CGPoint(x: button.frame.midX, y: button.frame.minY + 1), CGPoint(x: button.frame.midX, y: button.frame.maxY - 2)] {
                check(contrast(try color(point), panel) > 1.03, "both action bezels reach their common visible edges")
            }
        }
        let selected = try color(CGPoint(x: blur.frame.minX + 3, y: blur.frame.midY))
        let idle = try color(CGPoint(x: tools[0].frame.minX + 3, y: tools[0].frame.midY))
        check(abs(selected.redComponent - idle.redComponent) + abs(selected.greenComponent - idle.greenComponent) + abs(selected.blueComponent - idle.blueComponent) > 0.25, "selected tool has a persistent distinct background")
        for button in [blur, copyButton] {
            var white = 0
            for y in Int(button.frame.minY + 4)..<Int(button.frame.maxY - 4) {
                for x in Int(button.frame.minX + 4)..<Int(button.frame.maxX - 4) {
                    let pixel = try color(CGPoint(x: x, y: y))
                    if min(pixel.redComponent, pixel.greenComponent, pixel.blueComponent) > 0.9 { white += 1 }
                }
            }
            check(white > 5, "selected tool and primary action have white foregrounds in both themes")
        }
        copyButton.highlight(true)
        rep = try captureToolbar()
        let pressed = try color(CGPoint(x: copyButton.frame.minX + 8, y: copyButton.frame.midY))
        copyButton.highlight(false)
        rep = try captureToolbar()
        let normal = try color(CGPoint(x: copyButton.frame.minX + 8, y: copyButton.frame.midY))
        check(abs(pressed.redComponent - normal.redComponent) + abs(pressed.greenComponent - normal.greenComponent) + abs(pressed.blueComponent - normal.blueComponent) > 0.02, "primary action retains visible press feedback")
    }
    check(copyButton.action == NSSelectorFromString("doneAction"), "copy button uses the existing completion path")
    editor.beginText(at: CGPoint(x: 55, y: 160), value: "pending")
    gear.performClick(nil)
    check(!session.isOpen); expectEqual(writes, 1)
    expectEqual(editor.state.annotations.last?.text, "pending")
    expectEqual(events, [names[0], "copy", "close", names[1], names[2]])

    events.removeAll(); succeeds = false; copied = false
    session.begin(); session.selected()
    gear.performClick(nil)
    check(session.isOpen)
    expectEqual(events, [names[0], "copy"])
    succeeds = true
    gear.performClick(nil)
    check(!session.isOpen)
    expectEqual(events, [names[0], "copy", "copy", "close", names[1], names[2]])

    events.removeAll(); session.begin(); session.selected()
    copyButton.performClick(nil)
    check(!session.isOpen)
    expectEqual(events, [names[0], "copy", "close", names[1]])

    events.removeAll()
    let cancelledID = session.startCapture()
    session.cancelCapture(); session.cancelCapture()
    check(!session.completeCapture(cancelledID))
    expectEqual(events, [names[0], names[1]])
    events.removeAll()
    let failedID = session.startCapture()
    session.failCapture(cancelledID)
    session.failCapture(failedID); session.failCapture(failedID)
    expectEqual(events, [names[0], names[1]])
    for selected in [false, true] {
        events.removeAll()
        let id = session.startCapture()
        check(session.completeCapture(id))
        session.begin()
        if selected { session.selected() }
        let escape = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 53))
        editor.keyDown(with: escape)
        check(!session.isOpen)
        expectEqual(events.filter { $0 == names[0] }.count, 1)
        expectEqual(events.filter { $0 == names[1] }.count, 1)
        check(!events.contains(names[2]))
    }
    events.removeAll()
    _ = session.startCapture()
    session.discard(); session.discard()
    expectEqual(events, [names[0], names[1]])
}
