import AppKit
import ScreenCaptureKit
import HomyakCore
import BrathProtocol
import os

@MainActor public final class ScreenshotModule {
    private let hotkeys: HotkeyCenter
    private let settings: HomyakSettings
    private var stopped = false
    private let permission = ShotPermission()
    private var windows: [ShotWindow] = []
    private var activeEditor: ShotEditorView?
    private var previousApplication: NSRunningApplication?
    public var isScreenshotOpen: Bool { capturing || saving || session.isOpen || session.captureID != nil }
    private var capturing = false
    private var captureGeneration = 0
    private var recording = false
    private var registered = false
    private var videoRegistered = false
    private var videoSession: VideoSession?
    public var onVideoChange: (() -> Void)?
    public var onVideoCaptureBegin: (() -> Void)?
    public var onVideoCaptureEnd: (() -> Void)?
    public var videoIndicator: VideoIndicator { videoSession?.indicator ?? .idle }
    public var isVideoActive: Bool { videoSession?.isActive == true }
    private var settingsObserver: NSObjectProtocol?
    private var recordingObserver: NSObjectProtocol?
    private var resignObserver: NSObjectProtocol?
    private var activateObserver: NSObjectProtocol?
    private var workspaceObserver: NSObjectProtocol?
    private var environmentObservers: [NSObjectProtocol] = []
    private var screenObserver: NSObjectProtocol?
    private var displayIDs: Set<UInt32> = []
    private let logger = Logger(subsystem: "local.pult", category: "screenshot")
    private var activatingOverlay = false
    private var saving = false
    private var exportToken = ""
    private lazy var session: ShotSession = {
        let session = ShotSession(prepareWork: { [weak self] in
            guard let editor = self?.activeEditor else { throw ShotError.image }
            editor.commitText()
            let source = editor.source, state = editor.state, size = editor.bounds.size, scale = editor.scale
            return { try ShotRenderer.png(ShotRenderer.result(source, state: state, size: size, scale: scale)) }
        }, revision: { [weak self] in self?.activeEditor?.exportRevision }, copy: { [weak self] data, transient in
            guard let self else { return false }
            let pasteboard = NSPasteboard.general
            let item = ShotRenderer.pasteboardItem(png: data, transient: transient)
            self.exportToken = UUID().uuidString
            guard item.setString(self.exportToken, forType: NSPasteboard.PasteboardType("local.pult.screenshot-export")) else { return false }
            pasteboard.clearContents()
            return pasteboard.writeObjects([item])
        }, changeCount: { NSPasteboard.general.changeCount }, contains: { [weak self] _ in
            NSPasteboard.general.string(forType: NSPasteboard.PasteboardType("local.pult.screenshot-export")) == self?.exportToken
        }, captureAcceptedHistory: { [weak self] png, count, operation in
            ClipboardHistoryHook.shared.captureScreenshot(sourceBundleID: self?.previousApplication?.bundleIdentifier, changeCount: count, png: png, owned: true, operation: operation)
        })
        session.onReactivate = { [weak self] id in
            guard let self else { return }
            self.activateOverlay()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self else { return }
                let active = NSApp.isActive && self.windows.contains { $0.isKeyWindow }
                self.session.checkActivation(id, isActive: active, at: ProcessInfo.processInfo.systemUptime,
                                             application: self.activationKind(NSWorkspace.shared.frontmostApplication))
            }
        }
        session.onReactivated = { [weak self] in self?.log("reactivated") }
        session.onCheckStability = { [weak self] id, delay in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                let active = NSApp.isActive && self.windows.contains { $0.isKeyWindow }
                self.session.checkStableActivation(id, isActive: active, at: ProcessInfo.processInfo.systemUptime,
                                                   application: self.activationKind(NSWorkspace.shared.frontmostApplication))
            }
        }
        session.onCaptureCancelled = { [weak self] reason in
            guard let self else { return }
            self.hotkeys.unregister(id: "screenshot.escape")
            self.previousApplication = nil
            self.log("finish: " + reason.rawValue); self.log("closed")
        }
        session.onFinish = { [weak self] reason in self?.log("finish: " + reason.rawValue) }
        session.onFinishing = { [weak self] finishing in
            self?.windows.forEach { ($0.contentView as? ShotEditorView)?.exporting = finishing }
        }
        session.onHide = { [weak self] in self?.windows.forEach { $0.orderOut(nil) } }
        session.onClose = { [weak self] restore in
            guard let self else { return }
            self.windows.forEach { $0.orderOut(nil); $0.close() }
            self.windows.removeAll(); self.activeEditor = nil; self.displayIDs.removeAll()
            self.log("closed")
            let previous = self.previousApplication; self.previousApplication = nil
            if restore { previous?.activate(options: []) }
        }
        session.onFailure = { [weak self] message in self?.reportCopyFailure(message) }
        return session
    }()
    private var toast: NSPanel?
    private var toastDismiss: DispatchWorkItem?
    public var onStatusChange: (() -> Void)?
    public private(set) var captureFailure: String?
    public var status: String? {
        if recording { return "Снимки: запись сочетания" }
        if !videoRegistered { return VideoText.hotkeyOccupied }
        if !registered { return "Хоткей \(settings.screenshotHotkey.displayString) занят — выключите системное сочетание снимка области" }
        if !CGPreflightScreenCaptureAccess() { return "Снимки: разрешите «Запись экрана» в настройках macOS" }
        return captureFailure
    }
    public init(settings: HomyakSettings = .shared, hotkeys: HotkeyCenter = .shared) { self.settings = settings; self.hotkeys = hotkeys }
    public func start() {
        guard settings.screenshotsEnabled, settingsObserver == nil else { return }
        stopped = false
        MainStallWatchdog.shared.start()
        refreshHotkey()
        resignObserver = NotificationCenter.default.addObserver(forName: NSApplication.willResignActiveNotification, object: NSApp, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let application = NSWorkspace.shared.frontmostApplication
                if let application, application.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                    self.activationLost(application: application)
                } else {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, !NSApp.isActive else { return }
                        let frontmost = NSWorkspace.shared.frontmostApplication
                        let own = frontmost?.processIdentifier == ProcessInfo.processInfo.processIdentifier
                        self.activationLost(application: own ? nil : frontmost)
                    }
                }
            }
        }
        activateObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: NSApp, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.focusOverlay()
            }
        }
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                guard let self, let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
                self.activationLost(application: app)
            }
        }
        for (name, reason) in [(NSWorkspace.screensDidSleepNotification, ShotFinishReason.displaySleep),
                               (NSWorkspace.sessionDidResignActiveNotification, .sessionInactive)] {
            environmentObservers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.session.suspend(reason: reason) }
            })
        }
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.session.isOpen else { return }
                let current = Set(NSScreen.screens.compactMap { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value })
                if !self.displayIDs.isSubset(of: current) { self.session.suspend(reason: .displayDisconnected) }
            }
        }
        settingsObserver = NotificationCenter.default.addObserver(forName: .homyakSettingsDidChange, object: settings, queue: .main) { [weak self] note in
            let key = note.userInfo?["key"] as? String
            MainActor.assumeIsolated {
                guard let self else { return }
                if ["screenshotHotkey", "videoHotkey", "layoutCaseHotkey", "clipboardHotkey"].contains(key) { self.refreshHotkey() }
                if key == "screenshotDimLevel" {
                    self.windows.forEach { ($0.contentView as? ShotEditorView)?.dimLevel = self.settings.screenshotDimLevel }
                }
            }
        }
        recordingObserver = NotificationCenter.default.addObserver(forName: .homyakHotkeyRecordingChanged, object: nil, queue: .main) { [weak self] note in
            let value = note.userInfo?["recording"] as? Bool ?? false
            MainActor.assumeIsolated {
                guard let self else { return }
                self.recording = value
                if value {
                    self.hotkeys.unregister(id: "screenshot.area"); self.registered = false
                    self.hotkeys.unregister(id: "video.toggle"); self.videoRegistered = false
                    self.onStatusChange?()
                }
                else { self.refreshHotkey() }
            }
        }
    }
    public func stop() {
        videoSession?.stop(reason: .user)
        stopped = true
        captureGeneration += 1
        capturing = false
        hotkeys.unregister(id: "screenshot.area")
        registered = false
        hotkeys.unregister(id: "video.toggle")
        videoRegistered = false
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        if let recordingObserver { NotificationCenter.default.removeObserver(recordingObserver) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        if let activateObserver { NotificationCenter.default.removeObserver(activateObserver) }
        if let workspaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver) }
        environmentObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        environmentObservers.removeAll()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil; resignObserver = nil; activateObserver = nil; workspaceObserver = nil
        hotkeys.unregister(id: "screenshot.escape")
        let wasOpen = session.isOpen || session.captureID != nil
        if wasOpen { log("finish: stopped") }
        settingsObserver = nil; recordingObserver = nil
        let preservingExport = session.isFinishingExport
        session.discard()
        if !preservingExport {
            windows.forEach { $0.orderOut(nil); $0.close() }; windows.removeAll(); activeEditor = nil; displayIDs.removeAll()
            if wasOpen { log("closed") }
            previousApplication = nil
        }
        toastDismiss?.cancel(); toast?.orderOut(nil); toast = nil
    }
    public func retryHotkey() { if !registered || !videoRegistered { refreshHotkey() } }
    public func refreshHotkey() {
        guard settings.screenshotsEnabled, !stopped, !recording else { return }
        hotkeys.unregister(id: "video.toggle")
        registered = hotkeys.register(id: "screenshot.area", combo: settings.screenshotHotkey) { [weak self] in
            self?.log("hotkey"); self?.captureArea()
        }
        let legacyConflict = [settings.layoutCaseHotkey, settings.screenshotHotkey, settings.clipboardHotkey].contains(settings.videoHotkey)
        videoRegistered = !legacyConflict && hotkeys.register(id: "video.toggle", combo: settings.videoHotkey) { [weak self] in self?.toggleVideo() }
        onStatusChange?()
    }
    public func toggleVideo() {
        guard settings.screenshotsEnabled, !stopped, !recording, !isScreenshotOpen else { return }
        if videoSession == nil {
            let controls = VideoControlsWindow()
            let selection = VideoSystemSelection { [weak self, settings, hotkeys] in
                VideoSelectionController(dimLevel: settings.screenshotDimLevel, spaceHoldAvailable: SpaceHoldCenter.shared.isAvailable, hotkeys: hotkeys, controls: controls, requestMicrophone: { [weak self] completion in
                    guard let video = self?.videoSession else { completion(false); return }
                    video.requestMicrophone(completion)
                })
            }
            let video = VideoSession(makeRecorder: { VideoRecorder(source: ScreenCaptureVideoSource(), writer: AssetVideoWriter()) },
                selection: selection, files: VideoSystemFiles(settings: settings), clipboard: VideoSystemClipboard(), history: VideoSystemHistory(),
                clock: VideoSystemClock(), events: VideoSystemEvents(), displays: {
                    NSScreen.screens.compactMap { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value }
                }, microphoneAccess: VideoSystemMicrophone(), spaceHold: SpaceHoldCenter.shared,
                makeAura: { VoiceAuraWindow() }, chrome: VideoChrome(controls: controls), screenPermission: { [weak self] in
                    guard let self else { return false }
                    guard self.permission.check(preflight: { CGPreflightScreenCaptureAccess() }, request: { _ = CGRequestScreenCaptureAccess() }) else {
                        self.explainPermission(); self.onStatusChange?(); return false
                    }
                    return true
                }, snapped: { BrathEventSender.shared.send(.snapped) }, beginCapture: { [weak self] in
                    self?.onVideoCaptureBegin?()
                }, endCapture: { [weak self] in self?.onVideoCaptureEnd?() }, hotkeys: hotkeys)
            video.onChange = { [weak self] in self?.onVideoChange?() }
            videoSession = video
        }
        videoSession?.toggle()
    }

    public func finishVideoForTermination(_ completion: @escaping () -> Void) {
        guard let videoSession else { completion(); return }
        videoSession.finishForTermination(completion)
    }

    public func captureArea() {
        guard settings.screenshotsEnabled, !stopped, !recording, !isVideoActive else { return }
        if session.isSuspended {
            resumeEditor()
            return
        }
        guard !capturing, windows.isEmpty, !recording else { return }
        previousApplication = NSWorkspace.shared.frontmostApplication
        guard permission.check(preflight: { CGPreflightScreenCaptureAccess() }, request: { _ = CGRequestScreenCaptureAccess() }) else {
            explainPermission(); onStatusChange?(); return
        }
        toastDismiss?.cancel(); toast?.orderOut(nil); toast = nil
        guard hotkeys.register(id: "screenshot.escape", combo: KeyCombo(keyCode: 53, carbonModifiers: 0), handler: { [weak self] in
            self?.session.cancelCapture()
        }) else {
            log("capture failed: escape unavailable")
            captureFailure = "Снимки: не удалось включить отмену по Esc"
            showMessage(captureFailure ?? "Не удалось сделать снимок"); onStatusChange?(); return
        }
        capturing = true; captureFailure = nil
        MainStallWatchdog.shared.record(.screenshot)
        let captureID = session.startCapture()
        captureGeneration += 1
        let generation = captureGeneration
        log("capture start")
        Task { @MainActor [weak self] in
            guard let self, self.captureGeneration == generation else { return }
            defer {
                if self.captureGeneration == generation {
                    self.capturing = false
                    self.hotkeys.unregister(id: "screenshot.escape")
                    self.onStatusChange?()
                }
            }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard self.session.captureID == captureID else { return }
                let scope = ShotCaptureScope(overlayWindowIDs: Set(self.windows.map { UInt32($0.windowNumber) }))
                let excluded = content.windows.filter { scope.excludes(windowID: $0.windowID) }
                var captures: [(NSScreen, CGImage)] = []
                for screen in NSScreen.screens {
                    guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                          let display = content.displays.first(where: { $0.displayID == number.uint32Value }) else { throw ShotError.display }
                    let filter = SCContentFilter(display: display, excludingWindows: excluded)
                    let config = SCStreamConfiguration()
                    config.width = Int((screen.frame.width * screen.backingScaleFactor).rounded())
                    config.height = Int((screen.frame.height * screen.backingScaleFactor).rounded())
                    config.showsCursor = false
                    config.captureResolution = .best
                    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    guard self.session.captureID == captureID else { return }
                    captures.append((screen, image))
                }
                guard !captures.isEmpty else { throw ShotError.display }
                guard self.session.completeCapture(captureID) else { return }
                self.hotkeys.unregister(id: "screenshot.escape")
                self.log("capture done")
                self.show(captures)
            } catch {
                guard self.session.captureID == captureID else { return }
                self.session.failCapture(captureID)
                self.previousApplication = nil
                self.log("capture failed")
                self.log("finish: capture failed"); self.log("closed")
                self.captureFailure = "Снимки: не удалось захватить экран — проверьте разрешение «Запись экрана»"
                self.showMessage(self.captureFailure ?? "Не удалось сделать снимок")
            }
        }
    }
    private func explainPermission() {
        let alert = NSAlert()
        alert.messageText = "Разрешите Хомяку запись экрана"
        alert.informativeText = "Это нужно, чтобы заморозить экраны и выделить область снимка. В разделе «Запись экрана» включите Хомяка, затем повторите снимок. Если macOS попросит, перезапустите Хомяка. Содержимое снимков остаётся на этом Mac."
        alert.addButton(withTitle: "Открыть настройки")
        alert.addButton(withTitle: "Позже")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") { NSWorkspace.shared.open(url) }
    }
    private func show(_ captures: [(NSScreen, CGImage)]) {
        activeEditor = nil
        displayIDs = Set(captures.compactMap { ($0.0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value })
        session.begin()
        for (screen, image) in captures {
            let window = ShotWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.level = NSWindow.Level(rawValue: max(NSWindow.Level.screenSaver.rawValue, Int(CGShieldingWindowLevel())) + 1)
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            window.backgroundColor = .black; window.isOpaque = true; window.hasShadow = false
            window.hidesOnDeactivate = false
            window.acceptsMouseMovedEvents = true
            let view = ShotEditorView(image: image, size: screen.frame.size, scale: CGFloat(image.width) / screen.frame.width, dimLevel: settings.screenshotDimLevel)
            view.onSelected = { [weak self, weak view] in
                guard let self, let view else { return }
                self.activeEditor = view
                self.session.selected()
                self.session.copySelection()
                self.log("selection made")
                for w in self.windows { (w.contentView as? ShotEditorView)?.otherScreenEditing = w.contentView !== view }
            }
            view.onFinish = { [weak self] reason in self?.finish(reason: reason) }
            window.contentView = view
            windows.append(window)
        }
        log("overlay shown")
        session.activate()
    }
    private func log(_ event: String) { logger.notice("\(event, privacy: .public)") }
    private func activationKind(_ application: NSRunningApplication?) -> ShotActivationKind {
        application?.activationPolicy == .regular ? .regular : .background
    }
    private func activationLost(application: NSRunningApplication?) {
        guard session.captureID != nil || (session.isOpen && !session.isSuspended),
              application?.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        let kind = activationKind(application)
        log("activation lost: " + (application?.bundleIdentifier ?? "unknown") + " (" + kind.rawValue + ")")
        session.deactivate(for: kind)
    }
    private func activateOverlay() {
        guard session.isOpen, !session.isSuspended, !activatingOverlay else { return }
        activatingOverlay = true
        defer { activatingOverlay = false }
        NSApp.activate(ignoringOtherApps: true)
        focusOverlay()
    }
    private func focusOverlay() {
        guard session.isOpen, !session.isSuspended else { return }
        windows.forEach { $0.orderFrontRegardless() }
        let mouse = NSEvent.mouseLocation
        let focused = windows.first { $0.frame.contains(mouse) } ?? windows.first
        guard NSEvent.pressedMouseButtons == 0 || focused?.isKeyWindow != true else { return }
        focused?.makeKeyAndOrderFront(nil)
        if focused?.firstResponder == nil || focused?.firstResponder === focused {
            focused?.makeFirstResponder(focused?.contentView)
        }
    }
    private func finish(reason: ShotFinishReason) {
        guard !saving else { return }
        activeEditor?.errorMessage = nil
        let editor = activeEditor
        _ = session.finish(reason: reason) { [weak self, weak editor] attempt in
            guard let self, reason == .save else { return }
            guard let data = attempt.data else {
                let message = attempt.message(file: .failure(ShotError.image)) ?? ShotExportAttempt.copyError
                if attempt.clipboardChanged { self.showMessage(message) }
                else { self.reportCopyFailure(message) }
                return
            }
            self.saving = true
            Task { @MainActor [weak self, weak editor] in
                let result = await Task.detached(priority: .userInitiated) { () -> Result<URL, Error> in
                    Result { try ShotFiles.save(data) }
                }.value
                guard let self else { return }
                self.saving = false
                let message = attempt.message(file: result) ?? ShotExportAttempt.copyError
                if !attempt.copied, let editor, self.activeEditor === editor { self.reportCopyFailure(message) }
                else { self.showMessage(message) }
            }
        }
    }
    private func reportCopyFailure(_ message: String) {
        activeEditor?.errorMessage = message
        if session.isSuspended { showMessage(message + "\nПовторите \(settings.screenshotHotkey.displayString), чтобы вернуться к редактору.") }
    }
    private func resumeEditor() {
        guard session.resume() else { return }
        toastDismiss?.cancel(); toast?.orderOut(nil); toast = nil
        log("overlay shown")
        session.activate()
    }
    private func showMessage(_ message: String) {
        toastDismiss?.cancel(); toast?.orderOut(nil)
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1000, height: 700)
        let panel = NSPanel(contentRect: CGRect(x: area.midX - 280, y: area.minY + 70, width: 560, height: 100), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false; panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]; panel.hasShadow = true
        let label = NSTextField(wrappingLabelWithString: message)
        label.frame = CGRect(x: 18, y: 12, width: 524, height: 76); label.font = .systemFont(ofSize: 14, weight: .medium)
        panel.contentView?.addSubview(label); panel.orderFrontRegardless(); toast = panel
        let dismiss = DispatchWorkItem { [weak self, weak panel] in
            panel?.orderOut(nil)
            if self?.toast === panel { self?.toast = nil }
        }
        toastDismiss = dismiss
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: dismiss)
    }
}
