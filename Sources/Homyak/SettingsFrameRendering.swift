import AppKit
import ClipboardModule
import HomyakCore
import HomyakSettingsUI
import Darwin

private enum SettingsFrameError: Error, CustomStringConvertible {
    case invalidArguments, bitmap, topicMissing(String), focusUnavailable(String), popoverMissing(String), captureFailed(String), nativeDimensions([Int], [Int]), serialization(String)

    var description: String {
        switch self {
        case .invalidArguments: return "usage: --render-settings-frames <directory> --appearance light|dark [--topic id | --focus id]"
        case .bitmap: return "cannot create the 2x settings bitmap"
        case .topicMissing(let id): return "no settings help button with identifier settingsHelp.\(id)"
        case .focusUnavailable(let id): return "settingsHelp.\(id) did not become the real first responder"
        case .popoverMissing(let id): return "settingsHelp.\(id) did not open a visible native popover window"
        case .captureFailed(let message): return "native window capture failed: \(message)"
        case .nativeDimensions(let actual, let expected): return "native group capture has pixels \(actual), expected \(expected) at 2x; no resampling was applied"
        case .serialization(let message): return "cannot serialize native settings capture: \(message)"
        }
    }
}

/// No persistent or global defaults domains are consulted by the settings fixture.
private final class SettingsFrameDefaults: UserDefaults {
    private let lock = NSRecursiveLock()
    private var values: [String: Any] = [:]
    override func object(forKey key: String) -> Any? {
        lock.lock(); defer { lock.unlock() }
        return values[key]
    }
    override func set(_ value: Any?, forKey key: String) {
        lock.lock(); defer { lock.unlock() }
        values[key] = value
    }
    override func removeObject(forKey key: String) {
        lock.lock(); defer { lock.unlock() }
        values.removeValue(forKey: key)
    }
    override func register(defaults dictionary: [String: Any]) {
        lock.lock(); defer { lock.unlock() }
        values.merge(dictionary) { current, _ in current }
    }
    override func integer(forKey key: String) -> Int { object(forKey: key) as? Int ?? 0 }
    override func double(forKey key: String) -> Double { object(forKey: key) as? Double ?? 0 }
    override func bool(forKey key: String) -> Bool { object(forKey: key) as? Bool ?? false }
    override func data(forKey key: String) -> Data? { object(forKey: key) as? Data }
    override func string(forKey key: String) -> String? { object(forKey: key) as? String }
    override func stringArray(forKey key: String) -> [String]? { object(forKey: key) as? [String] }
}

@MainActor private final class SettingsFrameWindow: NSWindow {
    var offscreenKeyState = true
    override var isKeyWindow: Bool { offscreenKeyState || super.isKeyWindow }
    override var isMainWindow: Bool { offscreenKeyState || super.isMainWindow }
}

@MainActor enum SettingsFrameRendering {
    static func run(arguments: [String]) throws {
        guard arguments.count >= 4, arguments.first == "--render-settings-frames" else { throw SettingsFrameError.invalidArguments }
        let directory = URL(fileURLWithPath: arguments[1], isDirectory: true)
        var theme: String?
        var topic: String?
        var focus: String?
        var index = 2
        while index < arguments.count {
            guard index + 1 < arguments.count else { throw SettingsFrameError.invalidArguments }
            let value = arguments[index + 1]
            switch arguments[index] {
            case "--appearance":
                guard theme == nil, ["light", "dark"].contains(value) else { throw SettingsFrameError.invalidArguments }
                theme = value
            case "--topic":
                guard topic == nil, !value.isEmpty,
                      value.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0) }) else { throw SettingsFrameError.invalidArguments }
                topic = value
            case "--focus":
                guard focus == nil, !value.isEmpty,
                      value.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0) }) else { throw SettingsFrameError.invalidArguments }
                focus = value
            default: throw SettingsFrameError.invalidArguments
            }
            index += 2
        }
        guard topic == nil || focus == nil, let theme, let appearance = NSAppearance(named: theme == "dark" ? .darkAqua : .aqua) else { throw SettingsFrameError.invalidArguments }
        // Serialize the entire native fixture, including its AppKit window setup.
        // All processes use the same inode; never unlink this lock file.
        let captureLock = try (topic ?? focus).map { _ in try acquireCaptureLock() }
        defer { if let captureLock { Darwin.close(captureLock) } }
        NSApp.setActivationPolicy(.accessory)
        NSApp.appearance = appearance
        let defaults = SettingsFrameDefaults()
        let settings = HomyakSettings(defaults: defaults)
        settings.layoutVocabulary.add("учебное", action: .keep)
        settings.layoutVocabulary.add("sample", action: .convert)
        defer { settings.layoutVocabulary.flush() }
        let store = try ClipStore(path: ":memory:", cipher: HistoryCipher(key: Data(repeating: 7, count: 32)))
        try store.saveSnippet(title: "Ответ коллеге", text: "Спасибо, посмотрю сегодня.", hotkey: nil, now: 1_800_000_000)
        try store.saveSnippet(title: "Встреча", text: "Предлагаю обсудить на встрече.", hotkey: nil, now: 1_800_000_001)
        let hotkeys = HotkeyCenter(register: { _ in true }, unregister: { _ in })
        let clipboard = ClipboardModule(settings: settings, store: store, allowsGlobalHotkeys: false, observesPasteboard: false, hotkeys: hotkeys)
        clipboard.model.snippets = try store.snippets()
        let updates = UpdatePreferences(defaults: defaults)
        updates.status = "Установлена последняя версия"
        let view = SettingsView(settings: settings, clipboard: clipboard, applications: [:], permissionState: {
            SettingsPermissionState(screenCapture: true, inputMonitoring: false, accessibility: false)
        }, brathPreferences: BrathPreferences(defaults: defaults), updates: updates, loginState: {
            SettingsLoginState(isEnabled: true, statusText: "Запуск при входе и восстановление после падения включены.")
        }, version: "0.3.12")
        let window = SettingsFrameWindow(contentRect: view.bounds, styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        window.contentView = view
        window.becomeKey()
        window.becomeMain()
        defer { window.orderOut(nil); window.close() }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var texts: [String: [String]] = [:]
        var geometry: [String: [String: Any]] = [:]
        func record(_ name: String, captured: NSView, mode: String, pixels: [Int], screenFrame: NSRect? = nil, additional: [NSView] = []) {
            let children = ([captured] + additional).flatMap(descendants)
            let size = screenFrame?.size ?? captured.bounds.size
            texts[name] = children.compactMap(controlText).filter { !$0.isEmpty }
            geometry[name] = ["mode": mode, "scale": 2, "pixels": pixels,
                              "points": [size.width, size.height],
                              "controls": children.filter { !$0.isHiddenOrHasHiddenAncestor && $0 is NSControl }.map { child in
                let rect = screenFrame == nil ? child.convert(child.bounds, to: captured) :
                    (child.window?.convertToScreen(child.convert(child.bounds, to: nil)) ?? child.bounds)
                let origin = screenFrame?.origin ?? .zero
                let top = screenFrame?.maxY ?? captured.bounds.maxY
                return ["id": child.identifier?.rawValue ?? "", "class": String(describing: type(of: child)),
                        "text": controlText(child) ?? "", "rect": [rect.minX - origin.x, top - rect.maxY, rect.width, rect.height],
                        "fontSize": (child as? NSControl)?.font?.pointSize ?? 0] as [String: Any]
            }]
        }
        for section in SettingsView.sections {
            view.selectSection(section.0)
            settle(view)
            let captured = window.contentView?.superview ?? view
            let name = section.0
            let pixels = try captureView(captured, to: directory.appendingPathComponent(name + ".png"))
            record(name, captured: captured, mode: "offscreen-appkit", pixels: pixels)
        }
        if let topic = topic ?? focus {
            var button: NSButton?
            for section in SettingsView.sections {
                view.selectSection(section.0)
                settle(view)
                if let found = descendants(view).compactMap({ $0 as? NSButton }).first(where: { $0.identifier?.rawValue == "settingsHelp." + topic }) {
                    button = found
                    break
                }
            }
            guard let button else { throw SettingsFrameError.topicMissing(topic) }
            // A native popover needs a visible anchor. This is our isolated window only;
            // do not activate the application or make the window key.
            if let screen = NSScreen.main {
                window.setFrameOrigin(NSPoint(x: screen.visibleFrame.midX - window.frame.width / 2,
                                              y: screen.visibleFrame.midY - window.frame.height / 2))
            }
            // Real native materials must only see our opaque fixture, not the owner's
            // desktop. Keep the two fixture windows together without activating the app.
            let backdrop = NSWindow(contentRect: window.frame.insetBy(dx: -640, dy: -360), styleMask: .borderless, backing: .buffered, defer: false)
            backdrop.isReleasedWhenClosed = false
            backdrop.appearance = appearance
            backdrop.backgroundColor = .windowBackgroundColor
            backdrop.isOpaque = true
            backdrop.hasShadow = false
            backdrop.ignoresMouseEvents = true
            backdrop.level = .floating
            window.level = .floating
            defer { window.orderOut(nil); backdrop.orderOut(nil); backdrop.close() }
            backdrop.orderFrontRegardless()
            window.orderFrontRegardless()
            backdrop.order(.below, relativeTo: window.windowNumber)
            settle(view)
            if focus != nil {
                // Genuine keyboard focus needs our own process to be active. Keep the
                // previous app only in memory and restore it even if capture fails.
                let previousApplication = NSWorkspace.shared.frontmostApplication
                defer {
                    window.orderOut(nil)
                    backdrop.orderOut(nil)
                    if let previousApplication, previousApplication.processIdentifier != getpid() {
                        previousApplication.activate(options: [])
                    }
                }
                window.offscreenKeyState = false
                // This early renderer path never enters NSApplication.run(). Finish
                // AppKit launch explicitly before requesting native activation.
                NSApp.finishLaunching()
                NSApp.activate()
                window.makeKeyAndOrderFront(nil)
                let activationDeadline = Date().addingTimeInterval(2)
                while (!NSApp.isActive || !window.isKeyWindow) && Date() < activationDeadline {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.02))
                }
                guard NSApp.isActive, window.isKeyWindow else { throw SettingsFrameError.captureFailed("renderer fixture did not become active and key") }
                guard window.makeFirstResponder(button), window.firstResponder === button else { throw SettingsFrameError.focusUnavailable(topic) }
                settle(view)
                let name = "focus-" + topic
                let frame = window.frame
                let image = try ProcessInfo.processInfo.environment["HOMYAK_SETTINGS_PREVIEW_HOST_CAPTURE"] == "1"
                    ? captureThroughHost(window, frame: frame, directory: directory, to: directory.appendingPathComponent(name + ".png"))
                    : captureNativeGroup(window, frame: frame, to: directory.appendingPathComponent(name + ".png"))
                guard window.frame == frame, window.firstResponder === button, NSApp.isActive, window.isKeyWindow else { throw SettingsFrameError.captureFailed("focus or native window changed during capture") }
                record(name, captured: window.contentView?.superview ?? view, mode: "native-window-focus", pixels: [image.pixelsWide, image.pixelsHigh], screenFrame: frame)
                geometry[name]?["firstResponderID"] = button.identifier?.rawValue ?? ""
                geometry[name]?["applicationActive"] = NSApp.isActive
                geometry[name]?["keyWindow"] = window.isKeyWindow
            } else {
                let priorWindows = Set(NSApp.windows.map(ObjectIdentifier.init))
                button.performClick(nil)
                RunLoop.current.run(until: Date().addingTimeInterval(0.35))
                guard let popover = NSApp.windows.first(where: { !priorWindows.contains(ObjectIdentifier($0)) && $0.isVisible && $0.contentView != nil }) else {
                    throw SettingsFrameError.popoverMissing(topic)
                }
                defer { popover.orderOut(nil) }
                backdrop.setFrame(window.frame.union(popover.frame).insetBy(dx: -48, dy: -48), display: true)
                backdrop.order(.below, relativeTo: window.windowNumber)
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                let settingsFrame = window.frame, popoverFrame = popover.frame
                let groupFrame = settingsFrame.union(popoverFrame)
                let popupView = popover.contentView?.superview ?? popover.contentView!
                let contextName = "context-" + topic
                // screencapture includes attached popover windows in the parent's group.
                // Capture this group exactly once; derive the child image only by cropping.
                let group = try captureNativeGroup(window, frame: groupFrame, to: directory.appendingPathComponent(contextName + ".png"))
                guard window.frame == settingsFrame, popover.frame == popoverFrame else { throw SettingsFrameError.captureFailed("native group moved during capture") }
                let contextPixels = [group.pixelsWide, group.pixelsHigh]
                record(contextName, captured: window.contentView?.superview ?? view, mode: "native-window-group", pixels: contextPixels, screenFrame: groupFrame, additional: [popupView])
                geometry[contextName]?["groupFrame"] = [groupFrame.minX, groupFrame.minY, groupFrame.width, groupFrame.height]
                geometry[contextName]?["popoverFrame"] = [popoverFrame.minX, popoverFrame.minY, popoverFrame.width, popoverFrame.height]
                let name = "help-" + topic
                let pixels = try cropPopover(group, frame: popoverFrame, in: groupFrame, to: directory.appendingPathComponent(name + ".png"))
                record(name, captured: popupView, mode: "native-window-crop", pixels: pixels, screenFrame: popoverFrame)
            }
        }
        for (name, value) in [("texts.json", texts as Any), ("geometry.json", geometry as Any),
                              ("manifest.json", ["appearance": theme, "scale": 2, "fixture": "isolated-settings", "topic": topic ?? "", "focus": focus ?? ""] as [String: Any])] {
            try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent(name), options: .atomic)
        }
    }

    private static func acquireCaptureLock() throws -> Int32 {
        let descriptor = Darwin.open("/tmp/homyak-settings-frame-capture.lock", O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
        guard descriptor >= 0 else { throw SettingsFrameError.serialization(String(cString: strerror(errno))) }
        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0, attributes.st_uid == geteuid(), attributes.st_mode & S_IFMT == S_IFREG else {
            Darwin.close(descriptor)
            throw SettingsFrameError.serialization("lock must be a regular file owned by the current user")
        }
        while flock(descriptor, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            let message = String(cString: strerror(errno))
            Darwin.close(descriptor)
            throw SettingsFrameError.serialization(message)
        }
        return descriptor
    }

    private static func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

    private static func controlText(_ view: NSView) -> String? {
        guard !view.isHiddenOrHasHiddenAncestor else { return nil }
        if let popup = view as? NSPopUpButton { return popup.titleOfSelectedItem }
        if let text = view as? NSTextField { return text.stringValue }
        if let button = view as? NSButton { return button.title }
        return nil
    }

    private static func settle(_ view: NSView) {
        view.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        descendants(view).forEach { $0.needsDisplay = true }
        view.displayIfNeeded()
    }

    private static func captureView(_ view: NSView, to url: URL) throws -> [Int] {
        let width = Int((view.bounds.width * 2).rounded()), height = Int((view.bounds.height * 2).rounded())
        guard let raw = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let bitmap = raw.retagging(with: .sRGB) else { throw SettingsFrameError.bitmap }
        bitmap.size = view.bounds.size
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw SettingsFrameError.bitmap }
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            context.cgContext.setAllowsFontSmoothing(false)
            context.cgContext.setShouldSmoothFonts(false)
            view.displayIgnoringOpacity(view.bounds, in: context)
        }
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw SettingsFrameError.bitmap }
        try png.write(to: url, options: .atomic)
        return [width, height]
    }

    private static func captureThroughHost(_ window: NSWindow, frame: NSRect, directory: URL, to url: URL) throws -> NSBitmapImageRep {
        let request: [String: Any] = ["version": 1, "pid": getpid(), "windowNumber": window.windowNumber,
                                      "frame": [frame.minX, frame.minY, frame.width, frame.height]]
        let requestURL = directory.appendingPathComponent("host-focus-request.json")
        let completionURL = directory.appendingPathComponent("host-focus-complete.json")
        let imageURL = directory.appendingPathComponent("host-focus.png")
        try JSONSerialization.data(withJSONObject: request).write(to: requestURL, options: .atomic)
        let deadline = Date().addingTimeInterval(15)
        while !FileManager.default.fileExists(atPath: completionURL.path), Date() < deadline {
            guard NSApp.isActive, window.isKeyWindow else { throw SettingsFrameError.captureFailed("focus lost while waiting for host capture") }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        guard FileManager.default.fileExists(atPath: completionURL.path) else { throw SettingsFrameError.captureFailed("host capture timed out") }
        guard let result = try JSONSerialization.jsonObject(with: Data(contentsOf: completionURL)) as? [String: Any], result["success"] as? Bool == true else {
            let message = (try? JSONSerialization.jsonObject(with: Data(contentsOf: completionURL)) as? [String: Any])?["error"] as? String
            throw SettingsFrameError.captureFailed(message ?? "host capture failed")
        }
        guard let bitmap = NSBitmapImageRep(data: try Data(contentsOf: imageURL)) else { throw SettingsFrameError.bitmap }
        let actual = [bitmap.pixelsWide, bitmap.pixelsHigh]
        let expected = [Int((frame.width * 2).rounded()), Int((frame.height * 2).rounded())]
        guard actual == expected else { throw SettingsFrameError.nativeDimensions(actual, expected) }
        try Data(contentsOf: imageURL).write(to: url, options: .atomic)
        return bitmap
    }

    private static func captureNativeGroup(_ window: NSWindow, frame: NSRect, to url: URL) throws -> NSBitmapImageRep {
        guard NSApp.windows.contains(where: { $0 === window }), window.isVisible, window.windowNumber > 0 else { throw SettingsFrameError.popoverMissing("window") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-o", "-l", String(window.windowNumber), url.path]
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        process.waitUntilExit()
        let errorText = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        guard process.terminationStatus == 0, let bitmap = NSBitmapImageRep(data: try Data(contentsOf: url)) else { throw SettingsFrameError.captureFailed(errorText) }
        let actual = [bitmap.pixelsWide, bitmap.pixelsHigh]
        let expected = [Int((frame.width * 2).rounded()), Int((frame.height * 2).rounded())]
        guard actual == expected else { throw SettingsFrameError.nativeDimensions(actual, expected) }
        return bitmap
    }

    private static func cropPopover(_ bitmap: NSBitmapImageRep, frame: NSRect, in group: NSRect, to url: URL) throws -> [Int] {
        let rect = CGRect(x: ((frame.minX - group.minX) * 2).rounded(),
                          y: ((group.maxY - frame.maxY) * 2).rounded(),
                          width: (frame.width * 2).rounded(), height: (frame.height * 2).rounded())
        let bounds = CGRect(x: 0, y: 0, width: CGFloat(bitmap.pixelsWide), height: CGFloat(bitmap.pixelsHigh))
        guard frame.width > 0, frame.height > 0, group.contains(frame), bounds.contains(rect),
              let image = bitmap.cgImage?.cropping(to: rect) else { throw SettingsFrameError.captureFailed("popover crop is outside its native group") }
        let output = NSBitmapImageRep(cgImage: image)
        output.size = frame.size
        guard let png = output.representation(using: .png, properties: [:]) else { throw SettingsFrameError.bitmap }
        try png.write(to: url, options: .atomic)
        return [image.width, image.height]
    }
}
