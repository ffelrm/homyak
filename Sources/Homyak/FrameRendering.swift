import AppKit
import HomyakSettingsUI
import ClipboardModule
import HomyakCore
import CryptoKit
import CoreText
import ScreenshotModule

private enum FrameError: Error { case arguments, bitmap, image, timeout }

@MainActor private final class FrameSettingsWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}

private final class FrameDefaults: UserDefaults {
    private let lock = NSRecursiveLock()
    private var values: [String: Any] = [:]
    override func object(forKey defaultName: String) -> Any? {
        lock.lock(); defer { lock.unlock() }
        return values[defaultName]
    }
    override func set(_ value: Any?, forKey defaultName: String) {
        lock.lock(); defer { lock.unlock() }
        values[defaultName] = value
    }
    override func register(defaults registrationDictionary: [String: Any]) {
        lock.lock(); defer { lock.unlock() }
        values.merge(registrationDictionary) { current, _ in current }
    }
    override func integer(forKey defaultName: String) -> Int { object(forKey: defaultName) as? Int ?? 0 }
    override func double(forKey defaultName: String) -> Double { object(forKey: defaultName) as? Double ?? 0 }
    override func bool(forKey defaultName: String) -> Bool { object(forKey: defaultName) as? Bool ?? false }
    override func data(forKey defaultName: String) -> Data? { object(forKey: defaultName) as? Data }
    override func string(forKey defaultName: String) -> String? { object(forKey: defaultName) as? String }
    override func stringArray(forKey defaultName: String) -> [String]? { object(forKey: defaultName) as? [String] }
}

@MainActor private func bitmap(size: CGSize, scale: CGFloat) throws -> NSBitmapImageRep {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((size.width * scale).rounded()), pixelsHigh: Int((size.height * scale).rounded()), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), let rep = bitmap.retagging(with: .sRGB) else { throw FrameError.bitmap }
    rep.size = size
    return rep
}

@MainActor private func fixtureImage(size: CGSize, title: String) throws -> Data {
    let rep = try bitmap(size: size, scale: 1)
    guard let context = NSGraphicsContext(bitmapImageRep: rep) else { throw FrameError.bitmap }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    NSGradient(starting: .systemTeal, ending: .systemIndigo)?.draw(in: CGRect(origin: .zero, size: size), angle: 35)
    (title as NSString).draw(at: CGPoint(x: size.width * 0.08, y: size.height * 0.45), withAttributes: [.font: NSFont.systemFont(ofSize: max(14, size.width / 26), weight: .semibold), .foregroundColor: NSColor.white])
    NSGraphicsContext.restoreGraphicsState()
    guard let data = rep.representation(using: .png, properties: [:]) else { throw FrameError.image }
    return data
}

@MainActor private func seedFrames(store: ClipStore) throws -> (image: Int64, secret: Int64) {
    let now = Date().timeIntervalSince1970
    let sources = ["com.apple.Safari", "com.apple.mail", "com.apple.finder", "com.apple.Terminal"]
    let texts = [
        "План на сегодня: проверить окно истории, поиск и предпросмотр.",
        "Design review — clipboard history should stay within one third of the screen.",
        "https://example.org/guide?utm_source=newsletter&utm_campaign=autumn&chapter=2#preview",
        "func greeting(_ name: String) -> String {\n    return \"Привет, \\(name)!\"\n}\nprint(greeting(\"мир\"))",
        "Встреча в 15:30. Обсудим макеты и договоримся о следующем шаге.",
        String(repeating: "Длинная заметка: текст переносится и прокручивается внутри предпросмотра. English paragraph for the same note.\n\n", count: 45),
        "https://example.com/docs/clipboard",
        "Поиск по истории: макеты, заметки и ссылки доступны в одном окне.",
        "Спасибо! Изменения посмотрю после обеда.",
        "A short English message.",
        String(repeating: "VeryLongWord", count: 70),
        "Купить кофе, молоко и яблоки.",
        "git diff --stat\nswift build",
        "https://example.net/article?utm_medium=chat&lang=ru",
        "Заметки по проекту — версия 2\n• Размер окна\n• Прокрутка\n• Снимки",
        "The quick brown fox jumps over the lazy dog.",
        "Проверка Unicode: ёжик, café, 日本語, 🧭.",
        "Адрес: Калининград, учебная улица, 12.",
        "Release checklist: build, review, verify.",
        "Ещё одна короткая запись.",
        "С уважением, команда проекта."
    ]
    func insert(_ reps: [Representation], index: Int) throws -> Int64 {
        guard let clip = classify(Snapshot(items: [SnapshotItem(reps: reps)], sourceBundleID: sources[index % sources.count])) else { throw FrameError.image }
        let morning = Calendar.current.date(bySettingHour: 9, minute: 12, second: 0, of: Date(timeIntervalSince1970: now))!.timeIntervalSince1970
        return try store.upsert(clip, source: sources[index % sources.count], now: index == 6 ? morning : now - Double(index * 90))
    }
    for (index, text) in texts.enumerated() {
        let id = try insert([Representation(type: "public.utf8-plain-text", data: Data(text.utf8))], index: index)
        if index < 3 { try store.setPinned(id: id, true) }
    }
    let image = try insert([Representation(type: "public.png", data: fixtureImage(size: CGSize(width: 3456, height: 2234), title: "Хомяк · 3456 × 2234"))], index: 21)
    _ = try insert([Representation(type: "public.png", data: fixtureImage(size: CGSize(width: 180, height: 120), title: "Мини"))], index: 22)
    let fileItems = ["file:///Synthetic/Projects/Brief.pdf", "file:///Synthetic/Projects/Notes.txt"].map { SnapshotItem(reps: [Representation(type: "public.file-url", data: Data($0.utf8))]) }
    guard let files = classify(Snapshot(items: fileItems, sourceBundleID: "com.apple.finder")) else { throw FrameError.image }
    try store.upsert(files, source: "com.apple.finder", now: now - 23 * 90)
    let secret = try insert([Representation(type: "public.utf8-plain-text", data: Data(("glpat-" + String(repeating: "a", count: 20)).utf8))], index: 24)
    for (title, text) in [("Ответ клиенту", "Спасибо за сообщение! Вернёмся с ответом сегодня."), ("Подпись", "С уважением, Лев\nКоманда проекта"), ("Встреча", "Добрый день! Предлагаю встречу завтра в 15:30.")] {
        try store.saveSnippet(title: title, text: text, hotkey: nil)
    }
    return (image, secret)
}

@MainActor private final class ScreenCanvas: NSView {
    let panelFrame: CGRect
    init(size: CGSize, panelFrame: CGRect) {
        self.panelFrame = panelFrame
        super.init(frame: CGRect(origin: .zero, size: size))
    }
    required init?(coder: NSCoder) { fatalError() }
    private var labels: [(String, CGRect)] {
        let editor = bounds.insetBy(dx: bounds.width * 0.12, dy: bounds.height * 0.14)
        let title = ("Новое письмо", CGRect(x: editor.minX + 20, y: editor.maxY - 25, width: editor.width - 40, height: 18))
        return [title] + ["Кому: team@example.org", "Тема: Проверка истории буфера", "Добрый день!"].enumerated().map { index, text in
            (text, CGRect(x: editor.minX + 28, y: editor.maxY - 65 - CGFloat(index) * 34, width: editor.width - 56, height: 20))
        }
    }
    var visibleBackgroundTexts: [String] { labels.filter { !$0.1.intersects(panelFrame) }.map { $0.0 } }
    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedWhite: 0.48, alpha: 1).setFill()
        bounds.fill()
        let editor = bounds.insetBy(dx: bounds.width * 0.12, dy: bounds.height * 0.14)
        NSColor.textBackgroundColor.setFill()
        NSBezierPath(roundedRect: editor, xRadius: 10, yRadius: 10).fill()
        NSColor.windowBackgroundColor.setFill()
        CGRect(x: editor.minX, y: editor.maxY - 34, width: editor.width, height: 34).fill()
        for (text, rect) in labels {
            (text as NSString).draw(in: rect, withAttributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.textColor])
        }
        NSColor.separatorColor.setStroke()
        let fields = NSBezierPath()
        for offset in [70.0, 104.0] {
            fields.move(to: NSPoint(x: editor.minX + 20, y: editor.maxY - offset))
            fields.line(to: NSPoint(x: editor.maxX - 20, y: editor.maxY - offset))
        }
        fields.stroke()
        let body = labels.last!
        let textWidth = (body.0 as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 14)]).width
        NSColor.textColor.setFill()
        CGRect(x: body.1.minX + textWidth + 2, y: body.1.minY + 2, width: 1, height: 16).fill()
        NSGraphicsContext.saveGraphicsState()
        let outside = NSBezierPath(rect: bounds)
        outside.append(NSBezierPath(roundedRect: panelFrame, xRadius: 16, yRadius: 16))
        outside.windingRule = .evenOdd
        outside.addClip()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.shadowBlurRadius = 18
        shadow.shadowOffset = CGSize(width: 0, height: -5)
        shadow.set()
        NSColor.windowBackgroundColor.setFill()
        NSBezierPath(roundedRect: panelFrame, xRadius: 16, yRadius: 16).fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}

@MainActor private final class VideoFixtureCanvas: NSView {
    let selection: CGRect
    let selecting: Bool
    init(size: CGSize, selection: CGRect, selecting: Bool) {
        self.selection = selection
        self.selecting = selecting
        super.init(frame: CGRect(origin: .zero, size: size))
    }
    required init?(coder: NSCoder) { fatalError() }
    private func bar(_ rect: CGRect, _ color: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        NSColor.windowBackgroundColor.setFill()
        CGRect(x: 0, y: 0, width: 168, height: bounds.height).fill()
        NSColor.separatorColor.setFill()
        CGRect(x: 168, y: 0, width: 1, height: bounds.height).fill()
        let ink = NSColor.labelColor.withAlphaComponent(0.14)
        let soft = NSColor.labelColor.withAlphaComponent(0.08)
        for row in 0..<14 {
            let y = bounds.height - 40 - CGFloat(row) * 36
            NSColor.systemTeal.withAlphaComponent(0.55).setFill()
            NSBezierPath(ovalIn: CGRect(x: 14, y: y - 6, width: 22, height: 22)).fill()
            bar(CGRect(x: 44, y: y + 6, width: CGFloat(60 + (row * 37) % 70), height: 7), ink)
            bar(CGRect(x: 44, y: y - 6, width: CGFloat(80 + (row * 53) % 50), height: 6), soft)
        }
        let widths: [CGFloat] = [420, 360, 480, 300, 440, 390, 260, 470, 340, 410, 380, 450, 320, 400, 360]
        for (index, width) in widths.enumerated() {
            let y = bounds.height - 36 - CGFloat(index) * 34
            let mine = index % 4 == 2
            let x: CGFloat = mine ? bounds.width - 24 - width * 0.7 : 196
            let bubble = CGRect(x: x, y: y - 10, width: width * (mine ? 0.7 : 1), height: 24)
            (mine ? NSColor.controlAccentColor.withAlphaComponent(0.22) : soft).setFill()
            NSBezierPath(roundedRect: bubble, xRadius: 10, yRadius: 10).fill()
            bar(CGRect(x: bubble.minX + 12, y: bubble.midY - 3, width: bubble.width - 60, height: 6), ink)
        }
        NSColor.systemOrange.withAlphaComponent(0.65).setFill()
        NSBezierPath(roundedRect: CGRect(x: 196, y: 150, width: 150, height: 96), xRadius: 10, yRadius: 10).fill()
        ("Область записи" as NSString).draw(at: CGPoint(x: selection.minX + 24, y: selection.maxY - 40), withAttributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor.labelColor])
        if selecting {
            let shade = NSBezierPath(rect: bounds)
            shade.append(NSBezierPath(rect: selection)); shade.windingRule = .evenOdd
            NSColor.black.withAlphaComponent(0.7).setFill(); shade.fill()
            NSColor.white.setStroke()
            let outline = NSBezierPath(rect: selection.insetBy(dx: 0.5, dy: 0.5)); outline.lineWidth = 1; outline.stroke()
            for point in [CGPoint(x: selection.minX, y: selection.minY), CGPoint(x: selection.midX, y: selection.minY), CGPoint(x: selection.maxX, y: selection.minY),
                          CGPoint(x: selection.minX, y: selection.midY), CGPoint(x: selection.maxX, y: selection.midY),
                          CGPoint(x: selection.minX, y: selection.maxY), CGPoint(x: selection.midX, y: selection.maxY), CGPoint(x: selection.maxX, y: selection.maxY)] {
                let shape = NSBezierPath(roundedRect: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6), xRadius: 1, yRadius: 1)
                NSColor.white.setFill(); shape.fill()
                NSColor.black.withAlphaComponent(0.5).setStroke(); shape.lineWidth = 1; shape.stroke()
            }
        } else {
            NSColor.controlAccentColor.setStroke()
            let border = NSBezierPath(rect: selection.insetBy(dx: -1, dy: -1))
            border.lineWidth = 2
            border.stroke()
        }
    }
}

@MainActor enum FrameRendering {
    static func run(arguments: [String]) throws {
        guard arguments.count >= 2, arguments[0] == "--render-frames" else { throw FrameError.arguments }
        let folder = URL(fileURLWithPath: arguments[1], isDirectory: true)
        var screen = CGSize(width: 1728, height: 1117)
        var appearanceName: NSAppearance.Name = .aqua
        var index = 2
        while index < arguments.count {
            guard index + 1 < arguments.count else { throw FrameError.arguments }
            switch arguments[index] {
            case "--screen":
                let sides = arguments[index + 1].split(separator: "x")
                guard sides.count == 2, let width = Double(sides[0]), let height = Double(sides[1]), width.isFinite, height.isFinite, (640...8192).contains(width), (480...8192).contains(height) else { throw FrameError.arguments }
                screen = CGSize(width: width, height: height)
            case "--appearance":
                guard ["light", "dark"].contains(arguments[index + 1]) else { throw FrameError.arguments }
                appearanceName = arguments[index + 1] == "dark" ? .darkAqua : .aqua
            default: throw FrameError.arguments
            }
            index += 2
        }
        guard let appearance = NSAppearance(named: appearanceName) else { throw FrameError.arguments }
        NSApp.appearance = appearance
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let store = try ClipStore(path: ":memory:", cipher: HistoryCipher(key: key))
        let fixture = try seedFrames(store: store)
        let settings = HomyakSettings(defaults: FrameDefaults())
        settings.layoutVocabulary.add("Зюф", action: .keep)
        settings.layoutVocabulary.add("vexora", action: .convert)
        _ = settings.layoutVocabulary.signal("нюкса", action: .keep)
        let clipboard = ClipboardModule(settings: settings, store: store, allowsGlobalHotkeys: false, observesPasteboard: false)
        let model = clipboard.model
        model.records = try store.list()
        model.snippets = try store.snippets()
        let visible = CGRect(x: 0, y: 0, width: screen.width, height: screen.height - 25)
        let rendering = HistoryPanelRendering(model: model, visibleFrame: visible, destinationName: "Почта", destinationBundleID: "com.apple.mail", settings: settings)
        rendering.window.appearance = appearance
        guard let content = rendering.window.contentView else { throw FrameError.bitmap }
        let panelFrame = rendering.window.frame
        let canvas = ScreenCanvas(size: screen, panelFrame: panelFrame)
        canvas.appearance = appearance
        content.removeFromSuperview()
        rendering.window.contentView = canvas
        rendering.window.setContentSize(screen)
        content.frame = panelFrame
        content.autoresizingMask = []
        canvas.addSubview(content)
        func setRenderingMaterial(_ view: NSView) {
            (view as? NSVisualEffectView)?.blendingMode = .withinWindow
            view.subviews.forEach(setRenderingMaterial)
        }
        setRenderingMaterial(content)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var texts: [String: [String]] = [:]
        var rowGeometry: [String: [[String: Any]]] = [:]
        var controlGeometry: [String: [String: Any]] = [:]
        var typography: [String: [[String: Any]]] = [:]
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func capture(_ name: String, view: NSView = content) throws -> NSImage {
            let deadline = Date().addingTimeInterval(5)
            repeat {
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
                view.layoutSubtreeIfNeeded()
                view.displayIfNeeded()
            } while !rendering.isReady && Date() < deadline
            guard rendering.isReady else { throw FrameError.timeout }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            canvas.layoutSubtreeIfNeeded()
            func invalidate(_ view: NSView) {
                view.needsDisplay = true
                view.subviews.forEach(invalidate)
            }
            invalidate(canvas)
            if view !== canvas { invalidate(view) }
            canvas.displayIfNeeded()
            view.displayIfNeeded()
            let isPanel = view === content
            let captureView = isPanel ? canvas : view
            let captureRect = isPanel ? panelFrame : view.bounds
            let rep = try bitmap(size: captureView.bounds.size, scale: 2)
            guard let context = NSGraphicsContext(bitmapImageRep: rep) else { throw FrameError.bitmap }
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                if name.hasPrefix("09-settings-") {
                    context.cgContext.setAllowsFontSmoothing(false)
                    context.cgContext.setShouldSmoothFonts(false)
                    captureView.displayIgnoringOpacity(captureView.bounds, in: context)
                } else {
                    captureView.cacheDisplay(in: captureView.bounds, to: rep)
                }
            }
            let output: NSBitmapImageRep
            if isPanel {
                let rect = CGRect(x: captureRect.minX * 2, y: (canvas.bounds.maxY - captureRect.maxY) * 2, width: captureRect.width * 2, height: captureRect.height * 2)
                guard let cropped = rep.cgImage?.cropping(to: rect) else { throw FrameError.image }
                output = NSBitmapImageRep(cgImage: cropped)
                output.size = captureRect.size
            } else { output = rep }
            guard let data = output.representation(using: .png, properties: [:]) else { throw FrameError.image }
            try data.write(to: folder.appendingPathComponent(name + ".png"), options: .atomic)
            texts[name] = visibleTexts(view)
            if name.hasPrefix("09-settings-") || name == "25-typography" {
                typography[name] = descendants(view).compactMap { child in
                    guard let control = child as? NSControl, control is NSTextField || control is NSButton, !control.isHiddenOrHasHiddenAncestor, let font = control.font else { return nil }
                    let rect = control.convert(control.bounds, to: view)
                    var parent = control.superview
                    var effects: [String] = []
                    while let ancestor = parent {
                        if let effect = ancestor as? NSVisualEffectView { effects.append("\(effect.material.rawValue):\(effect.blendingMode.rawValue)") }
                        parent = ancestor.superview
                    }
                    let color = (control as? NSTextField)?.textColor?.usingColorSpace(.sRGB)
                    let text = (control as? NSButton)?.title ?? (control as? NSPopUpButton)?.titleOfSelectedItem ?? control.stringValue
                    return ["text": text, "class": String(describing: type(of: control)), "font": font.fontName, "size": font.pointSize,
                            "weight": NSFontManager.shared.weight(of: font), "traits": font.fontDescriptor.symbolicTraits.rawValue,
                            "textColor": color.map { [$0.redComponent, $0.greenComponent, $0.blueComponent, $0.alphaComponent] } ?? [],
                            "vibrancy": control.allowsVibrancy, "visualEffectAncestors": effects,
                            "heading": control.identifier?.rawValue == "settingsSectionHeading", "body": control.isDescendant(of: view === content ? content : view.window?.contentView ?? view),
                            "rect": [rect.minX * 2, (view.bounds.maxY - rect.maxY) * 2, rect.width * 2, rect.height * 2]]
                }
            }
            if isPanel, let tabs = descendants(content).first(where: { $0.identifier?.rawValue == "historyTabBar" }) {
                let rect = tabs.convert(tabs.bounds, to: content)
                controlGeometry[name] = ["tabs": [rect.minX * 2, (content.bounds.maxY - rect.maxY) * 2, rect.width * 2, rect.height * 2]]
            }
            if isPanel, let table = descendants(content).compactMap({ $0 as? NSTableView }).first {
                rowGeometry[name] = (0..<table.numberOfRows).compactMap { row in
                    guard let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) else { return nil }
                    var fields: [String: Any] = ["row": row]
                    for field in descendants(cell).compactMap({ $0 as? NSTextField }) {
                        guard let identifier = field.identifier?.rawValue, ["historyTitle", "historyTime"].contains(identifier) else { continue }
                        let key = identifier == "historyTime" ? "historyDetail" : identifier
                        let rect = field.convert(field.bounds, to: content)
                        fields[key] = [rect.minX * 2, (content.bounds.maxY - rect.maxY) * 2, rect.width * 2, rect.height * 2]
                    }
                    let rect = table.convert(table.rect(ofRow: row), to: content)
                    fields["bounds"] = [rect.minX * 2, (content.bounds.maxY - rect.maxY) * 2, rect.width * 2, rect.height * 2]
                    return fields
                }
            }
            let image = NSImage(size: captureRect.size)
            image.addRepresentation(output)
            return image
        }
        let opening = try capture("01-open")
        if let image = opening.representations.first as? NSBitmapImageRep,
           let cropped = image.cgImage?.cropping(to: CGRect(x: 0, y: 0, width: image.pixelsWide, height: 160)),
           let data = NSBitmapImageRep(cgImage: cropped).representation(using: .png, properties: [:]) {
            try data.write(to: folder.appendingPathComponent("00-header-2x.png"), options: .atomic)
        } else { throw FrameError.image }
        if let pinned = descendants(content).compactMap({ $0 as? NSButton }).first(where: { $0.identifier?.rawValue == "historyTabPinned" }),
           let search = descendants(content).compactMap({ $0 as? NSSearchField }).first {
            guard let entered = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: rendering.window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil) else { throw FrameError.image }
            pinned.mouseEntered(with: entered)
            _ = try capture("01-tabs-hover")
            pinned.highlight(true)
            _ = try capture("01-tabs-pressed")
            pinned.highlight(false)
            pinned.mouseExited(with: entered)
            guard rendering.window.makeFirstResponder(pinned) else { throw FrameError.image }
            _ = try capture("01-tabs-keyboard-focus")
            rendering.window.makeFirstResponder(search)
        }
        if let table = descendants(content).compactMap({ $0 as? NSTableView }).first {
            if let cell = table.view(atColumn: 0, row: 1, makeIfNecessary: true), let field = descendants(cell).compactMap({ $0 as? NSTextField }).first(where: { $0.identifier?.rawValue == "historyTitle" }) {
                let original = field.attributedStringValue
                let font = original.attribute(.font, at: 0, effectiveRange: nil) as? NSFont ?? .systemFont(ofSize: 13)
                field.attributedStringValue = NSAttributedString(string: "Оформление", attributes: [.font: font, .foregroundColor: NSColor.labelColor])
                _ = try capture("25-typography")
                field.attributedStringValue = original
            }
            table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
            _ = try capture("21-mouse-selection")
            rendering.setRowState(active: true, hoveredRow: 2)
            _ = try capture("22-hover")
            rendering.setRowState(active: false)
            _ = try capture("23-inactive")
            rendering.setRowState(active: true)
        }
        rendering.select(ids: [fixture.image])
        _ = try capture("02-image")
        rendering.search("истории")
        _ = try capture("03-search")
        rendering.search("")
        rendering.select(ids: [fixture.secret])
        _ = try capture("04-secret")
        rendering.select(ids: Array(model.filtered.prefix(3).map(\.id)))
        _ = try capture("05-multiselect")
        rendering.search("ответ")
        _ = try capture("06-snippets")
        let records = model.records
        model.records = []
        rendering.search("")
        _ = try capture("07-empty")
        model.records = records
        rendering.search("несуществующий-запрос-947")
        _ = try capture("08-notfound")
        let applicationFixtures = ["com.apple.Safari", "com.apple.mail", "com.apple.Terminal"]
        settings.excludedBundleIDs = applicationFixtures
        settings.layoutExcludedBundleIDs = applicationFixtures
        let applications = try SettingsApplication.fixtures(paths: ["/Applications/Safari.app", "/System/Applications/Mail.app", "/System/Applications/Utilities/Terminal.app"])
        let updates = UpdatePreferences(defaults: FrameDefaults())
        updates.status = "Установлена последняя версия"
        let sections = SettingsView.sections + [("general-update-ready", "Общие", "gearshape")]
        for section in sections {
            updates.isReady = section.0 == "general-update-ready"
            updates.status = updates.isReady ? "Обновление готово; установится во время простоя или при выходе" : "Установлена последняя версия"
            let settingsWindow = FrameSettingsWindow(contentRect: CGRect(x: 0, y: 0, width: 620, height: 386), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            settingsWindow.isReleasedWhenClosed = false
            settingsWindow.title = "Настройки Хомяка"
            settingsWindow.appearance = appearance
            let settingsView = SettingsView(settings: settings, clipboard: clipboard, applications: applications, permissionState: {
                SettingsPermissionState(screenCapture: true, inputMonitoring: false, accessibility: false)
            }, updates: updates, loginState: {
                SettingsLoginState(isEnabled: true, statusText: "Запуск при входе и восстановление после падения включены.")
            }, version: "0.3.6")
            settingsView.selectSection(section.0 == "general-update-ready" ? "general" : section.0)
            settingsWindow.contentView = settingsView
            settingsWindow.becomeKey()
            settingsWindow.becomeMain()
            controlGeometry["09-settings-" + section.0] = ["keyWindow": settingsWindow.isKeyWindow, "offscreenFixture": true]
            _ = try capture("09-settings-" + section.0, view: settingsWindow.contentView?.superview ?? settingsView)
        }
        let videoFixtures: [(String, VideoControlsState, Bool)] = [
            ("10-video-ready", .ready(microphone: false, canRecord: true), false),
            ("10-video-recording", .recording(elapsed: 12, microphone: false, audioFailure: nil), false),
            ("10-video-recording-mic", .recording(elapsed: 12, microphone: true, audioFailure: nil), false),
            ("10-video-saving", .saving, false),
            ("10-video-edge", .recording(elapsed: 12, microphone: false, audioFailure: nil), true),
            ("10-video-audio-off", .recording(elapsed: 12, microphone: false, audioFailure: "микрофон недоступен"), false)
        ]
        for (name, state, edge) in videoFixtures {
            let selection = CGRect(x: 80, y: edge ? 24 : 160, width: 640, height: 320)
            let selecting: Bool
            if case .ready = state { selecting = true } else { selecting = false }
            let view = VideoFixtureCanvas(size: CGSize(width: 800, height: 540), selection: selection, selecting: selecting)
            let controls = VideoControlsView()
            controls.update(state, spaceHoldAvailable: true)
            controls.frame = VideoControlsPlacement.frame(selection: selection, visibleFrame: view.bounds.insetBy(dx: 0, dy: 20))
            view.addSubview(controls)
            var auraRendered = false
            if case let .recording(_, microphone, failure) = state, microphone, failure == nil {
                let mic = controls.microphoneFrame.offsetBy(dx: controls.frame.minX, dy: controls.frame.minY)
                let speaking = VoiceAuraUniforms(time: 5.2, scale: 0.364, amplitude: 0.75, frequency: 1.25, brightness: 1.5, opacity: 1, zoom: 1)
                if let image = VoiceAuraRender.image(uniforms: speaking, dark: appearanceName == .darkAqua, pixels: 300) {
                    let aura = NSImageView(frame: VoiceAuraPlacement.ring(around: mic))
                    aura.image = NSImage(cgImage: image, size: aura.bounds.size)
                    aura.imageScaling = .scaleAxesIndependently
                    view.addSubview(aura)
                    auraRendered = true
                }
            }
            let window = FrameSettingsWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = appearance
            window.contentView = view
            controlGeometry[name] = ["panelInsideSelection": selection.contains(controls.frame), "panelVisible": view.bounds.contains(controls.frame), "auraRendered": auraRendered]
            _ = try capture(name, view: view)
            let url = folder.appendingPathComponent(name + ".png")
            if let rep = NSBitmapImageRep(data: try Data(contentsOf: url)), let full = rep.cgImage {
                let mic = controls.microphoneFrame.offsetBy(dx: controls.frame.minX, dy: controls.frame.minY)
                let around = controls.frame.union(VoiceAuraPlacement.ring(around: mic)).insetBy(dx: -24, dy: -16)
                let top = min(view.bounds.height, around.maxY), bottom = max(0, around.minY)
                let left = max(0, around.minX), right = min(view.bounds.width, around.maxX)
                let rect = CGRect(x: left * 2, y: (view.bounds.height - top) * 2, width: (right - left) * 2, height: (top - bottom) * 2)
                if let cropped = full.cropping(to: rect), let data = NSBitmapImageRep(cgImage: cropped).representation(using: .png, properties: [:]) {
                    try data.write(to: folder.appendingPathComponent(name + "-close.png"), options: .atomic)
                }
            }
        }
        rendering.search("")
        rendering.select(ids: [model.filtered[0].id])
        _ = try capture("10-onscreen", view: canvas)
        texts["10-onscreen"] = canvas.visibleBackgroundTexts + visibleTexts(content)
        rendering.selectTab(.pinned)
        rendering.select(ids: [model.filtered[0].id])
        _ = try capture("11-pinned")
        _ = try capture("12-pinned-tab")
        if let pin = descendants(content).compactMap({ $0 as? NSButton }).first(where: { $0.identifier?.rawValue == "historyPin" && !$0.isHidden }), let action = pin.action {
            NSApp.sendAction(action, to: pin.target, from: pin)
            _ = try capture("24-unpinned-undo")
            if let restore = descendants(content).compactMap({ $0 as? NSButton }).first(where: { $0.identifier?.rawValue == "restorePin" && !$0.isHidden }), let action = restore.action {
                NSApp.sendAction(action, to: restore.target, from: restore)
                _ = try capture("25-restored-pin")
            }
        }
        let menuDelegate = AppDelegate(settings: settings)
        let menu = "Контекстное меню строки\n" + describeMenu(rendering.rowMenu()) + "\nМеню Хомяка\n" + describeMenu(menuDelegate.menuForRendering(settings: settings))
        try menu.write(to: folder.appendingPathComponent("menu.txt"), atomically: true, encoding: .utf8)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try JSONSerialization.data(withJSONObject: typography, options: [.prettyPrinted, .sortedKeys]).write(to: folder.appendingPathComponent("typography.json"), options: .atomic)
        try JSONSerialization.data(withJSONObject: rowGeometry, options: [.prettyPrinted, .sortedKeys]).write(to: folder.appendingPathComponent("row-geometry.json"), options: .atomic)
        try JSONSerialization.data(withJSONObject: controlGeometry, options: [.prettyPrinted, .sortedKeys]).write(to: folder.appendingPathComponent("control-geometry.json"), options: .atomic)
        try encoder.encode(texts).write(to: folder.appendingPathComponent("texts.json"), options: .atomic)
    }

    private static func describeMenu(_ menu: NSMenu?) -> String {
        (menu?.items ?? []).map { item in
            if item.isSeparatorItem { return "—" }
            let flags = item.keyEquivalentModifierMask
            let keys = (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "") + (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "")
            let key = item.keyEquivalent == "\r" ? "↩" : item.keyEquivalent == "\u{8}" ? "⌫" : item.keyEquivalent.uppercased()
            return item.title + (key.isEmpty ? "" : "\t" + keys + key)
        }.joined(separator: "\n") + "\n"
    }

    private static func displayedText(_ field: NSTextField) -> String {
        let storage = NSTextStorage(attributedString: field.attributedStringValue)
        let full = NSRange(location: 0, length: storage.length)
        storage.addAttribute(.font, value: field.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize), range: full)
        if field.lineBreakMode == .byTruncatingMiddle {
            let marker = NSAttributedString.Key("HomyakTruncationToken")
            let token = NSAttributedString(string: "…", attributes: [.font: field.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize), marker: true])
            let line = CTLineCreateWithAttributedString(storage)
            let width = field.cell?.drawingRect(forBounds: field.bounds).width ?? field.bounds.width
            guard let truncated = CTLineCreateTruncatedLine(line, Double(width), .middle, CTLineCreateWithAttributedString(token)) else { return "" }
            return (CTLineGetGlyphRuns(truncated) as? [CTRun] ?? []).map { run in
                let attributes = CTRunGetAttributes(run) as NSDictionary
                if attributes[marker.rawValue] != nil { return "…" }
                let range = CTRunGetStringRange(run)
                return (storage.string as NSString).substring(with: NSRange(location: range.location, length: range.length))
            }.joined()
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = field.lineBreakMode
        storage.addAttribute(.paragraphStyle, value: paragraph, range: full)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: field.cell?.drawingRect(forBounds: field.bounds).size ?? field.bounds.size)
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = field.cell?.wraps == true ? field.maximumNumberOfLines : 1
        container.lineBreakMode = field.lineBreakMode
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        let glyphs = layout.glyphRange(for: container)
        var lines: [String] = []
        layout.enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, range, _ in
            let truncated = layout.truncatedGlyphRange(inLineFragmentForGlyphAt: range.location)
            let visible = truncated.location == NSNotFound ? range : NSRange(location: range.location, length: max(0, truncated.location - range.location))
            let characters = layout.characterRange(forGlyphRange: visible, actualGlyphRange: nil)
            var line = (storage.string as NSString).substring(with: characters)
            if truncated.location != NSNotFound {
                line += "…"
                let suffixStart = max(range.location, NSMaxRange(truncated))
                if suffixStart < NSMaxRange(range) {
                    let suffix = layout.characterRange(forGlyphRange: NSRange(location: suffixStart, length: NSMaxRange(range) - suffixStart), actualGlyphRange: nil)
                    line += (storage.string as NSString).substring(with: suffix)
                }
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    private static func visibleTexts(_ root: NSView) -> [String] {
        var result: [String] = []
        func visit(_ view: NSView) {
            guard !view.isHidden, !view.visibleRect.isEmpty else { return }
            var visible = view.bounds
            var ancestor = view
            while ancestor !== root, let parent = ancestor.superview {
                visible = parent.convert(visible, from: ancestor).intersection(parent.bounds)
                guard !visible.isEmpty else { return }
                ancestor = parent
            }
            if let tabs = view as? NSTabView { result += tabs.tabViewItems.map(\.label) }
            if let button = view as? NSButton {
                if button.imagePosition != .imageOnly, !button.title.isEmpty, button.title != "Button" { result.append(button.title) }
                return
            }
            if let field = view as? NSTextField {
                let text = field.stringValue.isEmpty ? field.placeholderString ?? "" : displayedText(field)
                if !text.isEmpty { result.append(text) }
            } else if let text = view as? NSTextView, let layout = text.layoutManager, let container = text.textContainer {
                let glyphs = layout.glyphRange(forBoundingRect: text.visibleRect, in: container)
                let range = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
                let value = (text.string as NSString).substring(with: range)
                if !value.isEmpty { result.append(value) }
            }
            view.subviews.forEach(visit)
        }
        visit(root)
        return result
    }
}
