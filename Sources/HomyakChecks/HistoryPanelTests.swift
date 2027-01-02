import AppKit
import ClipboardModule

@MainActor func historyPanelChecks() throws {
    for (width, height) in [(1728.0, 1080.0), (1440, 900), (1280, 720), (1024, 640)] {
        let frame = CGRect(x: 120, y: 40, width: width, height: height)
        let size = historyPanelSize(visibleFrame: frame)
        check(size.width * size.height <= width * height / 3 + 0.001, "panel area")
        check(size.width <= width * 0.9, "panel width")
        check(size.height <= height * 0.9, "panel height")
        check(abs(size.width / size.height - 880.0 / 520.0) < 0.000001, "panel aspect ratio")
        if width > 1024 { check(size.width >= 560 && size.height >= 360, "panel minimum when feasible") }
    }
    expectEqual(historyPanelSize(visibleFrame: CGRect(x: 0, y: 0, width: 3000, height: 2000)), CGSize(width: 880, height: 520))
    _ = NSApplication.shared
    let store = try makeStore()
    let model = HistoryModel(store: store)
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 3456, pixelsHigh: 2234, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), let png = rep.representation(using: .png, properties: [:]), let clip = classify(Snapshot(items: [SnapshotItem(reps: [Representation(type: "public.png", data: png)])], sourceBundleID: "com.apple.Safari")) else { throw CheckFailure() }
    let id = try store.upsert(clip, source: "com.apple.mail")
    let longText = String(repeating: "Длинный текст должен переноситься внутри предпросмотра. ", count: 100)
    let textClip = try require(classify(Snapshot(items: [SnapshotItem(reps: [Representation(type: "public.utf8-plain-text", data: Data(longText.utf8))])], sourceBundleID: nil)))
    try store.upsert(textClip, source: nil)
    model.records = try store.list()
    var pastes: [([Int64], Bool)] = []
    var drafts: [SnippetDraft] = []
    let rendering = HistoryPanelRendering(model: model, visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900), destinationName: "Почта", destinationBundleID: "com.apple.mail", onPaste: { pastes.append(($0, $1)) }, onCreateSnippet: { drafts.append($0) })
    for (index, screen) in [CGSize(width: 1728, height: 1080), CGSize(width: 1440, height: 900), CGSize(width: 1280, height: 720), CGSize(width: 1024, height: 640)].enumerated() {
        let visible = CGRect(origin: CGPoint(x: 100, y: 40), size: screen)
        rendering.visibleFrame = visible
        NotificationCenter.default.post(name: index.isMultiple(of: 2) ? NSWindow.didChangeScreenNotification : NSApplication.didChangeScreenParametersNotification, object: index.isMultiple(of: 2) ? rendering.window : NSApp)
        rendering.window.contentView?.layoutSubtreeIfNeeded()
        let ideal = historyPanelSize(visibleFrame: visible)
        expectEqual(rendering.window.frame.size, CGSize(width: floor(ideal.width), height: floor(ideal.height)))
        expectEqual(rendering.window.contentView?.bounds.size, rendering.window.frame.size)
        check(abs(rendering.window.frame.midX - visible.midX) < 1 && abs(rendering.window.frame.midY - visible.midY) < 1, "screen change recenters panel")
        check(visible.contains(rendering.window.frame), "changed screen contains panel")
    }
    rendering.visibleFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
    NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
    rendering.window.contentView?.layoutSubtreeIfNeeded()
    check(allSubviews(rendering.window.contentView).compactMap { $0 as? NSTextField }.contains { $0.stringValue == "Вставится в:" }, "paste destination prefix")
    check(allSubviews(rendering.window.contentView).compactMap { $0 as? NSTextField }.contains { $0.stringValue == "Почта" }, "paste destination name")
    let footerRoot = try require(rendering.window.contentView)
    let destinationPrefix = try require(allSubviews(footerRoot).compactMap { $0 as? NSTextField }.first { $0.stringValue == "Вставится в:" })
    let destination = try require(destinationPrefix.superview)
    let destinationFrame = destination.convert(destination.bounds, to: footerRoot)
    let actionButtons = allSubviews(footerRoot).compactMap { $0 as? NSButton }
    let primaryAction = try require(actionButtons.first { $0.title == "Вставить ↩" })
    let secondaryAction = try require(actionButtons.first { $0.title == "Только текст ⇧↩" })
    let primaryFrame = primaryAction.convert(primaryAction.bounds, to: footerRoot)
    let secondaryFrame = secondaryAction.convert(secondaryAction.bounds, to: footerRoot)
    expectEqual(primaryFrame.width, 112)
    expectEqual(footerRoot.bounds.maxX - primaryFrame.maxX, 16)
    expectEqual(primaryFrame.minX - secondaryFrame.maxX, 8)
    let initialBezelWidth = try buttonBezelWidth(primaryAction)
    check(abs(initialBezelWidth - 112) < 0.5, "primary button has a 112-point visible bezel")
    func checkFooter() {
        check(!destination.isHiddenOrHasHiddenAncestor && destination.bounds.width > 0, "paste destination remains visible in every state")
        check(allSubviews(destination).compactMap { $0 as? NSTextField }.filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue) == ["Вставится в:", "Почта"], "footer retains destination prefix and localized name")
        check(allSubviews(destination).compactMap { $0 as? NSImageView }.contains { $0.image != nil && !$0.isHiddenOrHasHiddenAncestor }, "footer retains destination application icon")
        expectEqual(destination.convert(destination.bounds, to: footerRoot), destinationFrame)
        expectEqual(primaryAction.convert(primaryAction.bounds, to: footerRoot), primaryFrame)
        check(secondaryAction.convert(secondaryAction.bounds, to: footerRoot) == secondaryFrame, "secondary footer geometry \(secondaryAction.convert(secondaryAction.bounds, to: footerRoot)) expected \(secondaryFrame)")
    }
    checkFooter()
    for text in allSubviews(rendering.window.contentView).compactMap({ $0 as? NSTextView }) {
        if let scroll = text.enclosingScrollView {
            check(text.frame.width <= scroll.contentSize.width + 0.01, "preview text fits scroll width")
            check((text.textContainer?.containerSize.width ?? .greatestFiniteMagnitude) <= text.frame.width, "preview text wraps")
        }
    }
    let separators = allSubviews(rendering.window.contentView).filter { ["historySeparator", "historyVerticalDivider"].contains($0.identifier?.rawValue ?? "") }
    expectEqual(separators.count, 3)
    for separator in separators { check(abs(min(separator.bounds.width, separator.bounds.height) - 0.5) < 0.01, "Retina frame rendering preserves half-point separators") }
    let before = rendering.window.frame
    let metadata = try require(allSubviews(rendering.window.contentView).first { $0.identifier?.rawValue == "previewMetadata" })
    let metadataFrame = metadata.frame
    model.records = try store.list()
    rendering.select(ids: [id])
    let deadline = Date().addingTimeInterval(5)
    while !rendering.isReady && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    check(rendering.isReady, "large preview completed")
    rendering.window.contentView?.layoutSubtreeIfNeeded()
    check(allSubviews(metadata).compactMap { $0 as? NSTextField }.contains { $0.stringValue.hasPrefix("Почта · ") }, "source metadata reuses the destination application's localized display name")
    let imageTable = try require(allSubviews(rendering.window.contentView).compactMap { $0 as? NSTableView }.first)
    let imageCell = try require(imageTable.view(atColumn: 0, row: imageTable.selectedRow, makeIfNecessary: true))
    let sourceIcon = try require(allSubviews(imageCell).first { $0.identifier?.rawValue == "rowSourceIcon" })
    let badge = try require(sourceIcon.superview)
    let leadingIcon = try require(allSubviews(imageCell).first { $0.identifier?.rawValue == "rowLeadingIcon" })
    let sourceRect = badge.convert(sourceIcon.alignmentRect(forFrame: sourceIcon.frame), from: sourceIcon.superview)
    let badgeRect = imageCell.convert(badge.bounds, from: badge)
    let leadingRect = imageCell.convert(leadingIcon.alignmentRect(forFrame: leadingIcon.frame), from: leadingIcon.superview)
    expectEqual(leadingIcon.bounds.size, NSSize(width: 24, height: 24))
    check(leadingIcon.clipsToBounds, "thumbnail artwork stays within the 24-point leading cell")
    expectEqual(sourceRect, NSRect(x: 1, y: 1, width: 12, height: 12))
    expectEqual(badgeRect.size, NSSize(width: 14, height: 14))
    check(badge.identifier?.rawValue == "rowSourceBadge" && !badge.isHidden, "image source occupies its own thumbnail badge")
    check(abs(badgeRect.maxX - leadingRect.maxX) < 0.5 && abs(badgeRect.minY - leadingRect.minY) < 0.5, "source badge stays inside the bottom-right of the leading cell")
    try checkRowServiceGeometry(imageCell)
    check(rendering.window.frame == before, "panel frame before \(before), after \(rendering.window.frame)")
    check(allSubviews(rendering.window.contentView).compactMap { $0 as? NSButton }.contains { $0.keyEquivalentModifierMask == [.shift] && !$0.isEnabled }, "image cannot paste as text")
    let textReturn = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.shift], timestamp: 0, windowNumber: rendering.window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    check(rendering.handleKeyEvent(textReturn), "image Shift-Return is handled")
    check(pastes.isEmpty, "image Shift-Return rejects paste at handler")
    let textButton = try require(allSubviews(rendering.window.contentView).compactMap { $0 as? NSButton }.first { $0.keyEquivalentModifierMask == [.shift] })
    check(NSApp.sendAction(try require(textButton.action), to: textButton.target, from: textButton), "invoke text action independently of button enabled state")
    check(pastes.isEmpty, "image direct text action rejects paste")
    check(rendering.rowMenu()?.items.contains { $0.title == "Сохранить как шаблон…" } == false, "image has no save template menu")
    let imageMenu = try require(rendering.rowMenu())
    expectEqual(imageMenu.items.last?.title, "Удалить")
    check(imageMenu.items.contains { $0.title == "Текст с картинки" })
    check(!imageMenu.items.contains { $0.title == "Исправить раскладку" || $0.title == "Убрать метки отслеживания" })
    let images = allSubviews(rendering.window.contentView).compactMap { $0 as? NSImageView }.filter { $0.image != nil && $0.bounds.width > 100 }
    check(!images.isEmpty, "large image reached preview")
    for image in images {
        check(image.bounds.width <= before.width && image.bounds.height <= before.height, "image fits panel")
        check(image.imageScaling == .scaleProportionallyDown, "image only scales down")
    }
    let first = try insert(store, "Первая строка", now: Date().timeIntervalSince1970)
    let second = try insert(store, "Вторая строка", now: Date().timeIntervalSince1970 + 1)
    model.records = try store.list()
    rendering.select(ids: [first])
    rendering.handleKeyEvent(textReturn)
    expectEqual(pastes.last?.0, [first])
    check(pastes.last?.1 == true, "text Shift-Return invokes plain text paste")
    rendering.select(ids: [first, second])
    rendering.window.contentView?.layoutSubtreeIfNeeded()
    let views = allSubviews(rendering.window.contentView)
    checkFooter()
    check(abs(try buttonBezelWidth(primaryAction) - initialBezelWidth) < 0.5, "multiple selection preserves the primary button's visible bezel width")
    check(views.compactMap { $0 as? NSTextView }.contains { $0.string == "Вторая строка\nПервая строка" }, "joined preview follows insertion order")
    let joinedPreview = try require(views.compactMap { $0 as? NSTextView }.first { $0.string == "Вторая строка\nПервая строка" })
    expectEqual((joinedPreview.attributedString().attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.paragraphSpacing, 8)
    check(views.compactMap { $0 as? NSTextField }.contains { $0.stringValue == "2 записи — вставятся одним текстом" }, "joined preview title")
    let buttons = views.compactMap { $0 as? NSButton }
    let normalReturn = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: rendering.window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    rendering.handleKeyEvent(normalReturn)
    expectEqual(pastes.last?.0, [second, first])
    check(pastes.last?.1 == false, "multiple insertion follows preview order")
    check(buttons.contains { $0.title == "Вставить 2 ↩" && $0.isEnabled && $0.keyEquivalent == "\r" && $0.keyEquivalentModifierMask.isEmpty }, "visible default insertion button")
    check(buttons.contains { $0.cell === rendering.window.defaultButtonCell && $0.isBordered && $0.bezelColor == .controlAccentColor }, "accent default insertion button")
    check(buttons.contains { $0.title == "Только текст ⇧↩" && $0.isEnabled && $0.keyEquivalentModifierMask == [.shift] }, "visible plain text action")
    if let primary = buttons.first(where: { $0.keyEquivalent == "\r" && $0.keyEquivalentModifierMask.isEmpty }), let secondary = buttons.first(where: { $0.keyEquivalentModifierMask == [.shift] }) {
        let primaryHeight = primary.bounds.height
        let secondaryHeight = secondary.bounds.height
        check(primary.controlSize == secondary.controlSize && abs(primaryHeight - secondaryHeight) < 1 && abs(primaryHeight - 26) < 1 && primary.isBordered && secondary.isBordered, "actions use matching standard control sizes and visible heights")
        check(abs(primary.convert(primary.bounds, to: rendering.window.contentView).midY - secondary.convert(secondary.bounds, to: rendering.window.contentView).midY) < 0.5, "action button visible centers align")
        let primaryTitle = primary.convert(try require(primary.cell).titleRect(forBounds: primary.bounds), to: rendering.window.contentView)
        let secondaryTitle = secondary.convert(try require(secondary.cell).titleRect(forBounds: secondary.bounds), to: rendering.window.contentView)
        check(abs(primaryTitle.midY - secondaryTitle.midY) < 0.5, "action button title baselines align: \(primaryTitle.midY), \(secondaryTitle.midY)")
        for button in [primary, secondary] {
            let captured = try captureButton(button)
            let scale = CGFloat(captured.pixelsHigh) / button.bounds.height
            var opaqueRows: [Int] = []
            for y in 0..<captured.pixelsHigh {
                var pixel = [Int](repeating: 0, count: captured.samplesPerPixel)
                captured.getPixel(&pixel, atX: captured.pixelsWide / 2, y: y)
                if pixel.count == 4 && pixel[3] > 250 { opaqueRows.append(y) }
            }
            let top = try require(opaqueRows.first)
            let bottom = try require(opaqueRows.last)
            check(abs(CGFloat(bottom - top + 1) / scale - 26) < 0.5, "action button \(button.title) visible bezel is 26 points high: \(CGFloat(bottom - top + 1) / scale)")
        }
        try checkInactiveButton(primary)
    } else { throw CheckFailure() }
    rendering.select(ids: [first, second, id])
    rendering.window.contentView?.layoutSubtreeIfNeeded()
    expectEqual(primaryAction.title, "Вставить 3 ↩")
    checkFooter()
    rendering.select(ids: [first, id])
    check(buttons.filter { $0.keyEquivalent == "\r" }.allSatisfy { !$0.isEnabled }, "mixed image selection cannot join")
    check(rendering.rowMenu()?.items.first(where: { $0.title == "Вставить" })?.isEnabled == false, "mixed image join menu disabled")
    check(rendering.window.frame == before, "multiple selection keeps panel frame")
    let fileItems = ["file:///tmp/one%20two.txt", "file:///tmp/three.txt"].map { SnapshotItem(reps: [Representation(type: "public.file-url", data: Data($0.utf8))]) }
    let fileClip = try require(classify(Snapshot(items: fileItems, sourceBundleID: "invalid.homyak.checks.Telegram")))
    let fileID = try store.upsert(fileClip, source: "invalid.homyak.checks.Telegram")
    model.records = try store.list()
    rendering.select(ids: [fileID])
    rendering.window.contentView?.layoutSubtreeIfNeeded()
    let fileCell = try require(imageTable.view(atColumn: 0, row: imageTable.selectedRow, makeIfNecessary: true))
    let fileTitle = try require(allSubviews(fileCell).compactMap { $0 as? NSTextField }.first { $0.identifier?.rawValue == "historyTitle" })
    expectEqual(fileTitle.stringValue, "2 файла: one two.txt, three.txt")
    rendering.handleKeyEvent(textReturn)
    expectEqual(pastes.last?.0, [fileID])
    check(pastes.last?.1 == true, "file text action reaches handler")
    check(rendering.rowMenu()?.items.contains { $0.title == "Сохранить как шаблон…" } == false, "files have no save template menu")
    check(buttons.contains { $0.keyEquivalentModifierMask == [.shift] && $0.isEnabled }, "files can paste as text")
    expectEqual(plainTextForPaste(kind: fileClip.kind, text: fileClip.text, items: try store.representations(id: fileID)), "/tmp/one two.txt\n/tmp/three.txt")
    let fallbackFooter = allSubviews(rendering.window.contentView).compactMap { $0 as? NSTextField }.first { $0.stringValue.hasPrefix("Telegram · ") }
    check(fallbackFooter != nil, "missing source application uses readable bundle suffix")
    check(fallbackFooter?.superview === metadata, "all clip types share the metadata component")
    check(fallbackFooter?.superview?.subviews.compactMap { $0 as? NSImageView }.contains { $0.image != nil && $0.bounds.width == 14 && $0.bounds.height == 14 } == true, "missing source application has a generic icon")
    let guardedFiles = ["file:///tmp/guarded.txt", "file:///tmp/other.txt"].map { SnapshotItem(reps: [Representation(type: "public.file-url", data: Data($0.utf8))]) }
    let guardedSecret = SnapshotItem(reps: [Representation(type: "public.utf8-plain-text", data: Data(("glpat-" + String(repeating: "z", count: 20)).utf8))])
    let guardedClip = try require(classify(Snapshot(items: guardedFiles + [guardedSecret], sourceBundleID: nil)))
    let guardedID = try store.upsert(guardedClip, source: nil)
    model.records = try store.list()
    let guardedRecord = try require(model.records.first { $0.id == guardedID })
    check(guardedRecord.expires != nil, "multi-file clipboard with a secret representation is protected")
    rendering.select(ids: [guardedID])
    rendering.window.contentView?.layoutSubtreeIfNeeded()
    let guardedCell = try require(imageTable.view(atColumn: 0, row: imageTable.selectedRow, makeIfNecessary: true))
    let guardedTitle = try require(allSubviews(guardedCell).compactMap { $0 as? NSTextField }.first { $0.identifier?.rawValue == "historyTitle" })
    check(guardedTitle.stringValue == guardedRecord.displayText, "protected file titles keep the same masking as every protected record")
    try store.delete(id: guardedID)
    let now = Date().timeIntervalSince1970
    for index in 0..<15 { _ = try insert(store, "Запись для прокрутки \(index)", now: now - Double(index + 1)) }
    let secretText = "glpat-" + String(repeating: "b", count: 20)
    let secretClip = try require(classify(Snapshot(items: [SnapshotItem(reps: [Representation(type: "public.utf8-plain-text", data: Data(secretText.utf8))])], sourceBundleID: nil)))
    let secretID = try store.upsert(secretClip, source: "com.apple.Safari", now: now - 36 * 60)
    model.records = try store.list()
    rendering.select(ids: [secretID])
    rendering.window.contentView?.layoutSubtreeIfNeeded()
    let table = try require(allSubviews(rendering.window.contentView).compactMap { $0 as? NSTableView }.first)
    let selectedRow = try require(table.rowView(atRow: table.selectedRow, makeIfNecessary: true))
    check(selectedRow.isSelected, "secret row remains selected after scrolling into view")
    check(selectedRow.visibleRect.height > 0, "selected secret row is visible")
    try checkSelectionFill(table: table, root: rendering.window.contentView!)
    let secretLabels = allSubviews(rendering.window.contentView).compactMap { $0 as? NSTextField }
    let secretMessage = try require(secretLabels.first { $0.stringValue == "Ключ доступа скрыт — вставится целиком" })
    let secretExpiry = try require(secretLabels.first { $0.stringValue == "Удалится из истории через 24 мин" })
    check(secretMessage.font == .systemFont(ofSize: 13) && secretMessage.textColor == .labelColor, "secret insertion explanation uses the content style")
    check(secretExpiry.font == .systemFont(ofSize: 11) && secretExpiry.textColor == .labelColor.withAlphaComponent(0.72), "secret expiry has the secondary metadata style")
    let messageRect = secretMessage.convert(secretMessage.bounds, to: rendering.window.contentView)
    let expiryRect = secretExpiry.convert(secretExpiry.bounds, to: rendering.window.contentView)
    check(abs(messageRect.minY - expiryRect.maxY - 8) < 0.5, "secret expiry is separated from its explanation by eight points")
    let secretMetadata = try require(secretLabels.first { $0.superview === metadata && $0.stringValue.hasPrefix("Safari · ") })
    check(secretMetadata.stringValue.hasSuffix(" · 26 байт"), "secret metadata preserves application, time and size")
    check(metadata.frame == metadataFrame && !metadata.isHidden, "secret metadata stays on the common preview baseline")
    let secretRecord = try require(model.records.first { $0.id == secretID })
    check(SnippetDraft(record: secretRecord) == nil, "secret cannot become template")
    check(rendering.rowMenu()?.items.contains { $0.title == "Сохранить как шаблон…" } == false, "secret has no save template menu")
    let secretRowIndex = table.selectedRow
    rendering.select(ids: [model.records[model.records.count - 2].id])
    rendering.window.contentView?.layoutSubtreeIfNeeded()
    check(!selectedRow.isSelected, "previous secret row is deselected")
    try checkSelectionFill(table: table, root: rendering.window.contentView!)
    try checkSelectionFill(table: table, root: rendering.window.contentView!, row: secretRowIndex, selected: false)
    check(rendering.window.frame == before, "destination and secret keep panel frame")
    let longRecord = try require(model.records.first { $0.text == longText })
    rendering.select(ids: [longRecord.id])
    let templateItem = try require(rendering.rowMenu()?.items.first { $0.title == "Сохранить как шаблон…" })
    check(NSApp.sendAction(try require(templateItem.action), to: templateItem.target, from: templateItem), "save template menu reaches handler")
    expectEqual(drafts.count, 1)
    expectEqual(drafts.first?.title, String(longText.prefix(40)))
    expectEqual(drafts.first?.text, longText)
    rendering.select(ids: [secretID])
    NSApp.sendAction(try require(templateItem.action), to: templateItem.target, from: templateItem)
    expectEqual(drafts.count, 1)
    let url = "https://example.org/" + String(repeating: "long-path/", count: 12) + "last-page?utm_source=test"
    let urlID = try insert(store, url, now: now + 2)
    model.records = try store.list()
    rendering.select(ids: [urlID])
    rendering.window.contentView?.layoutSubtreeIfNeeded()
    let urlRecord = try require(model.records.first { $0.id == urlID })
    expectEqual(urlRecord.kind, .url)
    expectEqual(SnippetDraft(record: urlRecord)?.text, url)
    let displayedURL = "example.org/" + String(repeating: "long-path/", count: 12) + "last-page"
    check(allSubviews(rendering.window.contentView).compactMap { $0 as? NSTextField }.contains { $0.stringValue == displayedURL && $0.lineBreakMode == .byTruncatingTail && $0.maximumNumberOfLines == 1 && $0.font == NSFont.systemFont(ofSize: 13) }, "URL list title shows only domain and path with tail truncation")
    let urlItem = try require(rendering.rowMenu()?.items.first { $0.title == "Сохранить как шаблон…" })
    NSApp.sendAction(try require(urlItem.action), to: urlItem.target, from: urlItem)
    expectEqual(drafts.last?.text, url)
    expectEqual(drafts.last?.title, String(url.prefix(40)))
    let tailID = try insert(store, "Новая строка вне видимой области", now: now - 86_400)
    model.records = try store.list()
    rendering.select(ids: [urlID])
    rendering.window.contentView?.layoutSubtreeIfNeeded()
    check(table.view(atColumn: 0, row: table.numberOfRows - 1, makeIfNecessary: false) == nil, "selection checkmark regression starts with an uncreated tail cell")
    rendering.select(ids: model.records.map(\.id))
    table.scrollRowToVisible(table.numberOfRows - 1)
    rendering.window.contentView?.layoutSubtreeIfNeeded()
    let tailCell = try require(table.view(atColumn: 0, row: table.numberOfRows - 1, makeIfNecessary: true))
    let tailCheck = try require(allSubviews(tailCell).compactMap { $0 as? NSImageView }.first { $0.identifier?.rawValue == "selectionCheckmark" })
    check(!tailCheck.isHidden, "newly visible selected row keeps its selection checkmark")
    try checkRowServiceGeometry(tailCell)
    rendering.select(ids: [tailID])
    rendering.window.contentView?.layoutSubtreeIfNeeded()
    check(tailCheck.isHidden, "single selection hides the multiple-selection checkmark")
    let searchText = String(repeating: "Начало записи 🧭. ", count: 8) + "Café needle в середине записи и ещё café."
    let otherSearchID = try insert(store, "Другой Café needle результат", now: now + 3)
    let searchID = try insert(store, searchText, now: now + 4)
    try store.setPinned(id: searchID, true)
    try store.setPinned(id: otherSearchID, true)
    model.records = try store.list()
    rendering.selectTab(.pinned)
    rendering.search("CAFE needle")
    try waitForHistorySearch(model)
    rendering.select(ids: [searchID])
    rendering.window.contentView?.layoutSubtreeIfNeeded()
    let searchCell = try require(table.view(atColumn: 0, row: table.selectedRow, makeIfNecessary: true))
    let searchLabel = try require(allSubviews(searchCell).compactMap { $0 as? NSTextField }.first { $0.stringValue.contains("Café needle") })
    check(searchLabel.stringValue.hasPrefix("Начало записи"), "search title starts at the beginning of the record")
    check(!searchLabel.stringValue.hasPrefix("…"), "search title is not cut to the match")
    let searchPreview = try require(allSubviews(rendering.window.contentView).compactMap { $0 as? NSTextView }.first { $0.string == searchText })
    for value in [searchLabel.attributedStringValue, searchPreview.attributedString()] {
        let match = (value.string as NSString).range(of: "Café")
        expectEqual(value.attribute(.font, at: match.location, effectiveRange: nil) as? NSFont, NSFont.systemFont(ofSize: 13, weight: .semibold))
        expectEqual(value.attribute(.font, at: 0, effectiveRange: nil) as? NSFont, NSFont.systemFont(ofSize: 13))
    }
    let match = (searchLabel.stringValue as NSString).range(of: "Café")
    expectEqual(searchLabel.attributedStringValue.attribute(.foregroundColor, at: match.location, effectiveRange: nil) as? NSColor, HistoryRowPalette.colors(dark: false, selected: true, active: true).text)
    check(table.numberOfRows >= 2, "search regression includes an unselected result")
    for row in 0..<table.numberOfRows {
        let cell = try require(table.view(atColumn: 0, row: row, makeIfNecessary: true))
        let label = try require(allSubviews(cell).compactMap { $0 as? NSTextField }.first { $0.stringValue.contains("Café needle") })
        let shortcut = try require(allSubviews(cell).compactMap { $0 as? NSTextField }.first { $0.stringValue.hasPrefix("⌘") })
        try checkRowServiceGeometry(cell)
        let titleBaseline = label.convert(NSPoint(x: 0, y: label.bounds.minY + label.firstBaselineOffsetFromTop), to: cell).y
        let shortcutBaseline = shortcut.convert(NSPoint(x: 0, y: shortcut.bounds.minY + shortcut.firstBaselineOffsetFromTop), to: cell).y
        check(abs(titleBaseline - shortcutBaseline) < 0.5, "shortcut and search title share the first baseline")
        let range = (label.stringValue as NSString).range(of: "Café")
        expectEqual(label.attributedStringValue.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont, NSFont.systemFont(ofSize: 13, weight: .semibold))
        expectEqual(label.attributedStringValue.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor, table.selectedRowIndexes.contains(row) ? HistoryRowPalette.colors(dark: false, selected: true, active: true).text : NSColor.labelColor)
    }
    rendering.handleKeyEvent(normalReturn)
    expectEqual(pastes.last?.0, [searchID])
    let snippetText = String(repeating: "Начало шаблона. ", count: 6) + "Готовый ответ клиенту"
    try store.saveSnippet(title: "Рабочая заготовка", text: snippetText, hotkey: nil)
    model.snippets = try store.snippets()
    rendering.search("ответ")
    try waitForHistorySearch(model)
    rendering.window.contentView?.layoutSubtreeIfNeeded()
    let snippetCell = try require(table.view(atColumn: 0, row: table.selectedRow, makeIfNecessary: true))
    check(allSubviews(snippetCell).compactMap { $0 as? NSTextField }.contains { $0.stringValue.hasPrefix("Начало шаблона") && $0.stringValue.contains("ответ") }, "template body search starts at the beginning of the template")
    let protectedSnippet = String(repeating: " ", count: 3988) + "glpat-" + String(repeating: "a", count: 20)
    try store.saveSnippet(title: "Защищённая заготовка", text: protectedSnippet, hotkey: nil)
    model.snippets = try store.snippets()
    rendering.search("glpat")
    try waitForHistorySearch(model)
    rendering.window.contentView?.layoutSubtreeIfNeeded()
    let protectedCell = try require(table.view(atColumn: 0, row: table.selectedRow, makeIfNecessary: true))
    check(allSubviews(protectedCell).compactMap { $0 as? NSTextField }.allSatisfy { !$0.stringValue.contains("glpat") }, "template search masks complete secrets before excerpt truncation")
    let protectedPreview = try require(allSubviews(rendering.window.contentView).first { $0.identifier?.rawValue == "historyPreview" })
    check(allSubviews(protectedPreview).compactMap { $0 as? NSTextView }.allSatisfy { !$0.string.contains("glpat") }, "template search keeps protected preview masked")
    rendering.selectTab(.recent)
    let largeText = String(repeating: "a", count: 100_000)
    let largeID = try insert(store, largeText, now: now + 5)
    model.records = try store.list()
    rendering.search("a")
    try waitForHistorySearch(model)
    rendering.select(ids: [largeID])
    let largePreview = try require(allSubviews(rendering.window.contentView).compactMap { $0 as? NSTextView }.first { $0.string == largeText })
    expectEqual(largePreview.attributedString().attribute(.font, at: 0, effectiveRange: nil) as? NSFont, NSFont.systemFont(ofSize: 13, weight: .semibold))
    expectEqual(largePreview.attributedString().attribute(.font, at: 5000, effectiveRange: nil) as? NSFont, NSFont.systemFont(ofSize: 13))
    rendering.search("")
    let wrappedURL = "https://example.org/guide?utm_source=newsletter&utm_campaign=autumn&chapter=2#preview"
    let wrappedID = try insert(store, wrappedURL, now: now + 6)
    model.records = try store.list()
    rendering.select(ids: [wrappedID])
    rendering.window.contentView?.layoutSubtreeIfNeeded()
    let shortURLCell = try require(table.view(atColumn: 0, row: table.selectedRow, makeIfNecessary: true))
    expectEqual(allSubviews(shortURLCell).compactMap { $0 as? NSTextField }.first { $0.identifier?.rawValue == "historyTitle" }?.stringValue, "example.org/guide")
    expectEqual(model.records.first { $0.id == wrappedID }?.text, wrappedURL)
    let urlPreview = try require(allSubviews(rendering.window.contentView).compactMap { $0 as? NSTextView }.first { $0.string == wrappedURL })
    let layout = try require(urlPreview.layoutManager)
    layout.ensureLayout(for: try require(urlPreview.textContainer))
    var lines: [String] = []
    layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) { _, _, _, glyphs, _ in
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        lines.append((wrappedURL as NSString).substring(with: characters))
    }
    check(lines.count > 1, "URL preview exercises wrapping")
    check(lines.dropLast().allSatisfy { $0.last.map { "/?&=#".contains($0) } == true }, "URL preview prefers separators without changing text")
    rendering.handleKeyEvent(normalReturn)
    expectEqual(pastes.last?.0, [wrappedID])
    let root = try require(rendering.window.contentView)
    let search = try require(allSubviews(root).compactMap { $0 as? NSSearchField }.first)
    check(search.isEditable && search.isSelectable, "search retains native text entry and selection")
    let editor = try require(rendering.window.fieldEditor(true, for: search) as? NSTextView)
    let cell = try require(search.cell as? NSSearchFieldCell)
    let originalQuery = search.stringValue
    search.stringValue = "истории"
    cell.select(withFrame: search.bounds, in: search, editor: editor, delegate: nil, start: 0, length: 0)
    let editorFrame = search.convert(editor.bounds, from: editor)
    let font = try require(search.font)
    check(abs(editorFrame.minY - search.bounds.minY - ((font.ascender - font.xHeight) / 2).rounded(.down)) < 0.5, "native field editor matches the optical search text offset")
    expectEqual(editor.string, "истории")
    cell.endEditing(editor)
    search.stringValue = originalQuery
    let searchFrame = search.convert(search.bounds, to: root)
    model.records = []
    rendering.search("")
    root.layoutSubtreeIfNeeded()
    expectEqual(search.convert(search.bounds, to: root), searchFrame)
    checkFooter()
    check(!primaryAction.isEnabled && !secondaryAction.isEnabled, "empty history disables actions while retaining the complete footer")
    let disabledBezelWidth = try buttonBezelWidth(primaryAction)
    check(abs(disabledBezelWidth - initialBezelWidth) < 0.5, "disabled primary button preserves the full 112-point visible bezel: \(disabledBezelWidth) vs \(initialBezelWidth)")
    let emptyHint = try require(allSubviews(root).compactMap { $0 as? NSTextField }.first { $0.identifier?.rawValue == "emptyHint" })
    let instructionWidth = emptyHint.alignmentRect(forFrame: emptyHint.frame).width
    check(instructionWidth <= 320 && instructionWidth > 300, "empty instruction stays within a 320-point block")
    expectEqual(emptyHint.font, NSFont.systemFont(ofSize: 12))
    check(abs(root.bounds.maxY - searchFrame.maxY - 10) < 0.5 && searchFrame.height == 28, "empty search keeps its position and height above the tabs")
    let emptyPreview = try require(allSubviews(root).first { $0.identifier?.rawValue == "historyPreview" })
    check(emptyPreview.subviews.isEmpty && emptyPreview.bounds.width > 300, "empty history preserves a silent preview region")
    let emptyBlock = try require(allSubviews(root).first { $0.identifier?.rawValue == "emptyHistoryBlock" })
    let emptyFrame = emptyBlock.convert(emptyBlock.bounds, to: root)
    check(abs(emptyFrame.midX - root.bounds.midX) < 0.5 && abs(emptyFrame.midY - (root.bounds.midY - 17)) < 0.5, "empty history is centered across the full area between tab header and actions")
    let divider = try require(allSubviews(root).first { $0.identifier?.rawValue == "historyVerticalDivider" })
    check(divider.isHidden, "empty history hides the vertical divider")
    check(!allSubviews(root).compactMap { $0 as? NSTextField }.contains { $0.stringValue == "Здесь появится предпросмотр" }, "empty history has one invitation")
    for scroll in allSubviews(root).compactMap({ $0 as? NSScrollView }) {
        check(!scroll.drawsBackground && !scroll.contentView.drawsBackground, "scroll surfaces preserve the shared material")
    }
    rendering.search("missing")
    try waitForHistorySearch(model)
    root.layoutSubtreeIfNeeded()
    check(!divider.isHidden, "an unmatched search restores the split view")
    check(emptyBlock.convert(emptyBlock.bounds, to: root).midX < root.bounds.midX, "an unmatched search keeps its message in the list")
}

@MainActor private func checkRowServiceGeometry(_ cell: NSView) throws {
    func rect(_ identifier: String) throws -> NSRect {
        let view = try require(allSubviews(cell).first { $0.identifier?.rawValue == identifier })
        return cell.convert(view.alignmentRect(forFrame: view.frame), from: view.superview)
    }
    let shortcut = try rect("historyShortcut")
    let checkmark = try rect("selectionCheckmark")
    let time = try rect("historyTime")
    check(abs(shortcut.width - 32) < 0.5 && abs(cell.bounds.maxX - 20 - shortcut.maxX - 8) < 0.5, "shortcut column is 32 points with eight points to the selection edge")
    let pin = try rect("historyPin")
    check(abs(pin.midX - shortcut.midX) < 0.5 && abs(pin.midY - time.midY) < 0.5, "pin cell is centered below the shortcut on the time axis")
    let trash = try rect("historyDelete")
    check(abs(pin.minX - trash.maxX - 12) < 0.5 && abs(trash.midY - pin.midY) < 0.5 && trash.size == pin.size, "trash shares the pin artwork size and time axis with twelve points between artwork")
    check(abs(trash.minX - checkmark.maxX - 6) < 0.5 && abs(checkmark.width - 12) < 0.5, "multiple-selection checkmark has a permanent twelve-point cell left of the actions")
    let title = try rect("historyTitle")
    check(!title.intersects(trash.insetBy(dx: -6, dy: -6)), "delete hit area never overlaps the title")
    check(abs(shortcut.minX - title.maxX - 32) < 0.5, "every title reserves room for the trash hit area before the fixed shortcut column")
    check(abs(time.minX - title.minX) < 0.5, "time always begins on the title vertical")
    check(abs(cell.bounds.height - 40) < 0.5, "two-line history rows have a forty-point step")
    let typeView = try require(allSubviews(cell).first { $0.identifier?.rawValue == "rowTypeSymbol" })
    if !typeView.isHidden {
        let type = try rect("rowTypeSymbol")
        check(abs(type.minX - time.maxX - 6) < 0.5 && abs(type.midY - time.midY) < 0.5, "content type follows time with six-point spacing")
    }
    check(abs(checkmark.midY - time.midY) < 0.5, "multiple-selection checkmark shares the time axis")
}

@MainActor private func checkSelectionFill(table: NSTableView, root: NSView, row: Int? = nil, selected: Bool = true) throws {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(root.bounds.width * 2), pixelsHigh: Int(root.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { throw CheckFailure() }
    bitmap.size = root.bounds.size
    root.cacheDisplay(in: root.bounds, to: bitmap)
    let rect = table.rect(ofRow: row ?? table.selectedRow)
    let point = root.convert(NSPoint(x: rect.maxX - 24, y: rect.midY), from: table)
    let color = try require(bitmap.colorAt(x: Int(point.x * 2), y: Int((root.isFlipped ? point.y : root.bounds.maxY - point.y) * 2))?.usingColorSpace(.deviceRGB))
    let backgroundPoint = root.convert(NSPoint(x: rect.minX + 2, y: rect.midY), from: table)
    let background = bitmap.colorAt(x: Int(backgroundPoint.x * 2), y: Int((root.isFlipped ? backgroundPoint.y : root.bounds.maxY - backgroundPoint.y) * 2))
    let expected = try require((selected ? HistoryRowPalette.colors(dark: root.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua, selected: true, active: true).background : background)?.usingColorSpace(.deviceRGB))
    check(abs(color.redComponent - expected.redComponent) < 0.05 && abs(color.greenComponent - expected.greenComponent) < 0.05 && abs(color.blueComponent - expected.blueComponent) < 0.05, "scrolled row selection fill matches selected=\(selected): \(color), expected \(expected)")
}

@MainActor private func captureButton(_ button: NSButton) throws -> NSBitmapImageRep {
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(button.bounds.width * 2), pixelsHigh: Int(button.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), let bitmap = rep.retagging(with: .sRGB) else { throw CheckFailure() }
    bitmap.size = button.bounds.size
    button.effectiveAppearance.performAsCurrentDrawingAppearance {
        button.cacheDisplay(in: button.bounds, to: bitmap)
    }
    let encoded = try require(bitmap.representation(using: .png, properties: [:]))
    return try require(NSBitmapImageRep(data: encoded))
}

@MainActor private func buttonBezelWidth(_ button: NSButton) throws -> CGFloat {
    let bitmap = try captureButton(button)
    let columns = (0..<bitmap.pixelsWide).filter { x in
        var pixel = [Int](repeating: 0, count: bitmap.samplesPerPixel)
        bitmap.getPixel(&pixel, atX: x, y: bitmap.pixelsHigh / 2)
        return pixel.count == 4 && pixel[3] > 20
    }
    return CGFloat(try require(columns.last) - require(columns.first) + 1) * button.bounds.width / CGFloat(bitmap.pixelsWide)
}

@MainActor private func checkInactiveButton(_ button: NSButton) throws {
    let captured = try captureButton(button)
    let accent = try require(NSColor.controlAccentColor.usingColorSpace(.sRGB))
    let isNeutralAccent = accent.saturationComponent <= 0.1
    var accentPixels = 0
    var whitePixels = 0
    for y in (captured.pixelsHigh / 3)..<(captured.pixelsHigh * 2 / 3) {
        for x in (captured.pixelsWide / 10)..<(captured.pixelsWide * 9 / 10) {
            var pixel = [Int](repeating: 0, count: captured.samplesPerPixel)
            captured.getPixel(&pixel, atX: x, y: y)
            guard pixel.count == 4, pixel[3] > 229 else { continue }
            let color = NSColor(srgbRed: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255, blue: CGFloat(pixel[2]) / 255, alpha: 1)
            let components = [color.redComponent, color.greenComponent, color.blueComponent]
            let linear = components.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            let contrast = 1.05 / (0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2] + 0.05)
            let hueDifference = abs(color.hueComponent - accent.hueComponent)
            let matchesAccent = isNeutralAccent ? color.saturationComponent <= 0.1 : color.saturationComponent > 0.1 && min(hueDifference, 1 - hueDifference) < 0.02
            if matchesAccent && contrast >= 4.5 { accentPixels += 1 }
            if color.redComponent > 0.95 && color.greenComponent > 0.95 && color.blueComponent > 0.95 { whitePixels += 1 }
        }
    }
    check(!NSApp.isActive && !button.window!.isVisible, "button rendering check uses inactive hidden panel")
    check(accentPixels > 20, "inactive primary button preserves neutral fill or accent hue with white contrast at least 4.5")
    check(whitePixels > 5, "inactive primary button has white text")
}

@MainActor private func allSubviews(_ view: NSView?) -> [NSView] {
    guard let view else { return [] }
    return view.subviews.flatMap { [$0] + allSubviews($0) }
}
