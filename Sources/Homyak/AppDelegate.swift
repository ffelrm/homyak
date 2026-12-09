import AppKit
import HomyakSettingsUI
import HomyakUpdates
import ServiceManagement
import HomyakCore
import ClipboardModule
import ScreenshotModule
import LayoutModule
import Carbon.HIToolbox
import os

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var loginTimer: Timer?
    private var interfaceStarted = false
    private var updates: UpdateController?
    private let brath = BrathLauncher(enabled: BrathPreferences.shared.isEnabled)
    private let terminationReply = TerminationReplyGuard()
    private var recordingFailure: String?
    private var hotkeyRegistered = false
    private var stateItem: NSMenuItem?
    private var hotkeyStateItem: NSMenuItem?
    private var statusItem: NSStatusItem?
    private var layout: LayoutModule?
    private var layoutItem: NSMenuItem?
    private var layoutStateItem: NSMenuItem?
    private var clipboard: ClipboardModule?
    private var screenshots: ScreenshotModule?
    private var screenshotItem: NSMenuItem?
    private var videoItem: NSMenuItem?
    private var statusMenu: NSMenu?
    private var videoTerminationPending = false
    private var screenshotStateItem: NSMenuItem?
    private let settings: HomyakSettings
    private var settingsWindow: NSWindow?
    private var settingsObserver: NSObjectProtocol?
    private var recordingObserver: NSObjectProtocol?
    private var recordingHotkey = false
    private var reportedConflicts = Set<String>()
    private var historyItem: NSMenuItem?
    private var pauseItem: NSMenuItem?
    private var clearItem: NSMenuItem?
    private var loginItem: NSMenuItem?
    private var whatsNew: WhatsNewState?
    private var whatsNewItem: NSMenuItem?
    private var whatsNewWindow: NSWindow?

    init(settings: HomyakSettings = .shared) {
        self.settings = settings
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(showSettings), name: .homyakOpenSettings, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(syncBrath), name: BrathPreferences.didChange, object: BrathPreferences.shared)

    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let freshInstall = (try? ClipStore.defaultPath()).map { !FileManager.default.fileExists(atPath: $0) } ?? false
        whatsNew = WhatsNewState(currentVersion: version, isFreshInstall: freshInstall)
        settings.appearance.apply()
        MainStallWatchdog.shared.start()
        let updates = UpdateController(preferences: .shared, canInstallImmediately: { [weak self] in
            self?.screenshots?.isScreenshotOpen != true && self?.screenshots?.isVideoActive != true
        }, hasOpenWindows: { [weak self] in
            UpdateController.hasOpenWindows(NSApp.windows, statusItemWindow: self?.statusItem?.button?.window) ||
                self?.clipboard?.isHistoryOpen == true || self?.screenshots?.isScreenshotOpen == true || self?.screenshots?.isVideoActive == true
        })
        self.updates = updates
        updates.start()
        LoginLaunchController.shared.canHandoff = { [weak self] in
            guard let self else { return false }
            return !UpdateController.hasOpenWindows(NSApp.windows, statusItemWindow: self.statusItem?.button?.window) &&
                self.clipboard?.isHistoryOpen != true && self.screenshots?.isScreenshotOpen != true && self.screenshots?.isVideoActive != true
        }
        LoginLaunchController.shared.prepareForChange = { [weak updates] completion in
            guard let updates else { completion(false); return }
            updates.prepareForLaunchChange(completion)
        }
        LoginLaunchController.shared.cancelChange = { [weak updates] in updates?.cancelLaunchChange() }
        LoginLaunchController.shared.afterChange = { NSApp.terminate(nil) }
        loginTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated { LoginLaunchController.shared.retryPendingChange() }
        }
        if Bundle.main.object(forInfoDictionaryKey: "HOMYAKLocalUpdateTesting") as? Bool == true {
            startInterface()
        } else {
            LoginLaunchController.shared.bootstrap(installed: CommandLine.arguments.contains("--login-installed")) { [weak self] in self?.startInterface() }
        }
    }

    private func startInterface() {
        guard !interfaceStarted else { return }
        interfaceStarted = true
        brath.start()
        recordingObserver = NotificationCenter.default.addObserver(forName: .homyakHotkeyRecordingChanged, object: nil, queue: .main) { [weak self] notification in
            let recording = notification.userInfo?["recording"] as? Bool ?? false
            MainActor.assumeIsolated {
                guard let self else { return }
                self.recordingHotkey = recording
                if recording { HotkeyCenter.shared.unregister(id: "clipboard.history"); self.hotkeyRegistered = false; self.updateMenu() }
                else { self.registerHotkey() }
            }
        }
        buildMenu()
        startModules()
        loadClipboard()
        settingsObserver = NotificationCenter.default.addObserver(forName: .homyakSettingsDidChange, object: settings, queue: .main) { [weak self] notification in
            let key = notification.userInfo?["key"] as? String
            MainActor.assumeIsolated {
                if key == "clipboardHotkey" { self?.registerHotkey() }
                if key == "clipboardEnabled" || key == "screenshotsEnabled" || key == "layoutEnabled" { self?.startModules() }
                if key == "appearance" { self?.settings.appearance.apply() }
                self?.updateMenu()
            }
        }
    }

    private func loadClipboard() {
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    let path = try ClipStore.defaultPath()
                    let keyURL = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("history.key")
                    return try ClipStore(path: path, cipher: HistoryKeyFile.loadOrCreate(at: keyURL))
                }
            }.value
            guard let self else { return }
            switch result {
            case .success(let store):
                let clipboard = ClipboardModule(settings: self.settings, store: store)
                self.clipboard = clipboard
                clipboard.onStatusChange = { [weak self] in self?.updateMenu() }
                clipboard.onCreateSnippet = { [weak self] draft in self?.openSettings(draft: draft) }
                clipboard.onSnippetHotkeysChange = { [weak self] in
                    self?.screenshots?.retryHotkey()
                    self?.layout?.retryHotkey()
                }
                if self.settings.clipboardEnabled {
                    clipboard.start(onReady: { [weak self] in self?.importCopyLessIfRequested() })
                } else {
                    self.importCopyLessIfRequested()
                }
                self.updateMenu()
            case .failure(let error):
                self.recordingFailure = error is HistoryKeyError ? "Буфер: запись остановлена — нет ключа" : "Буфер: запись остановлена — ошибка базы"
                Logger(subsystem: "local.pult", category: "app").error("Clipboard recording unavailable")
                self.updateMenu()
            }
        }
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    private func startModules() {
        if settings.clipboardEnabled {
            if !hotkeyRegistered { registerHotkey() }
            clipboard?.start()
        } else {
            HotkeyCenter.shared.unregister(id: "clipboard.history")
            hotkeyRegistered = false
            clipboard?.stop()
        }
        if settings.screenshotsEnabled {
            if screenshots == nil {
                let screenshots = ScreenshotModule(settings: settings)
                self.screenshots = screenshots
                screenshots.onStatusChange = { [weak self] in self?.updateMenu() }
                screenshots.onVideoChange = { [weak self] in self?.updateMenu() }
                screenshots.onVideoCaptureBegin = { [weak self] in self?.brath.holdLaunches() }
                screenshots.onVideoCaptureEnd = { [weak self] in self?.brath.releaseLaunches() }
                screenshots.start()
            } else { screenshots?.start() }
        } else {
            screenshots?.stop()
            if let screenshots, screenshots.isVideoActive {
                screenshots.finishVideoForTermination { [weak self, weak screenshots] in
                    guard let self, !self.settings.screenshotsEnabled, self.screenshots === screenshots else { return }
                    self.screenshots = nil
                    self.updateMenu()
                }
            } else { screenshots = nil }
        }
        if settings.layoutEnabled {
            if layout == nil {
                let layout = LayoutModule(settings: settings)
                self.layout = layout
                layout.onStatusChange = { [weak self] in self?.updateMenu() }
                layout.start()
            }
        } else {
            layout?.stop()
            layout = nil
        }
        updateMenu()
    }

    private func importCopyLessIfRequested() {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--import-copyless") else { return }
        let show: (String) -> Void = { message in
            let alert = NSAlert()
            alert.messageText = message
            alert.addButton(withTitle: "ОК")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
        guard arguments.indices.contains(index + 1), !arguments[index + 1].hasPrefix("--") else {
            show("Не удалось открыть архив CopyLess: укажите путь после --import-copyless.")
            return
        }
        guard let clipboard else {
            show("Не удалось перенести историю CopyLess: хранилище буфера недоступно.")
            return
        }
        clipboard.importCopyLess(at: URL(fileURLWithPath: arguments[index + 1]), completion: show)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if videoTerminationPending { return .terminateLater }
        layout?.beginTermination()
        if let screenshots, screenshots.isVideoActive {
            let decision = updates?.prepareToTerminate() ?? .terminateNow
            if decision == .terminateCancel { layout?.cancelTermination(); return decision }
            if decision == .terminateLater { return decision }
            videoTerminationPending = true
            terminationReply.arm { sender.reply(toApplicationShouldTerminate: true) }
            screenshots.finishVideoForTermination { [weak self] in
                HistoryShutdown.shared.drain { self?.terminationReply.complete() }
            }
            return .terminateLater
        }
        let reply = { [weak self] in self?.terminationReply.complete(); return }
        let decision: NSApplication.TerminateReply
        if let updates { decision = updates.prepareToTerminate(shutdown: .shared, reply: reply) }
        else {
            HistoryShutdown.shared.drain(completion: reply)
            decision = .terminateLater
        }
        if decision == .terminateLater {
            terminationReply.arm {
                Logger(subsystem: "local.pult", category: "shutdown").notice("termination reply")
                sender.reply(toApplicationShouldTerminate: true)
            }
        }
        if decision == .terminateCancel { layout?.cancelTermination() }
        return decision
    }

    func applicationWillTerminate(_ notification: Notification) {
        brath.stop()
        updates?.applicationWillTerminate()
        screenshots?.stop()
        layout?.stop()
        clipboard?.stop()
        HotkeyCenter.shared.unregister(id: "clipboard.history")
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        if let recordingObserver { NotificationCenter.default.removeObserver(recordingObserver) }
    }

    @objc private func syncBrath() {
        brath.setEnabled(BrathPreferences.shared.isEnabled)
    }

    private func buildMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let image = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: "Хомяк")
        image?.isTemplate = true
        item.button?.image = image
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        let state = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        state.isEnabled = false
        menu.addItem(state)
        stateItem = state
        let hotkeyState = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        hotkeyState.isEnabled = false
        menu.addItem(hotkeyState)
        hotkeyStateItem = hotkeyState
        let shotState = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        shotState.isEnabled = false
        menu.addItem(shotState)
        screenshotStateItem = shotState
        populateCommands(menu)
        item.menu = menu
        statusMenu = menu
        item.button?.target = self
        item.button?.action = #selector(toggleVideo)
        statusItem = item
        updateMenu()
    }

    func menuForRendering(settings: HomyakSettings) -> NSMenu {
        let menu = NSMenu()
        populateCommands(menu)
        historyItem?.keyEquivalent = settings.clipboardHotkey.menuKeyEquivalent
        historyItem?.keyEquivalentModifierMask = settings.clipboardHotkey.menuModifierFlags
        screenshotItem?.keyEquivalent = settings.screenshotHotkey.menuKeyEquivalent
        screenshotItem?.keyEquivalentModifierMask = settings.screenshotHotkey.menuModifierFlags
        let videoShortcut = ![settings.layoutCaseHotkey, settings.screenshotHotkey, settings.clipboardHotkey].contains(settings.videoHotkey)
        videoItem?.keyEquivalent = videoShortcut ? settings.videoHotkey.menuKeyEquivalent : ""
        videoItem?.keyEquivalentModifierMask = videoShortcut ? settings.videoHotkey.menuModifierFlags : []
        updateModuleVisibility(settings: settings)
        return menu
    }

    private func populateCommands(_ menu: NSMenu) {
        layoutItem = add("Автопереключение раскладки", action: #selector(toggleLayout), to: menu)
        let layoutState = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        layoutState.isEnabled = false
        menu.addItem(layoutState)
        layoutStateItem = layoutState
        historyItem = add("История буфера", action: #selector(showHistory), to: menu)
        screenshotItem = add("Снимок области", action: #selector(showScreenshot), to: menu)
        videoItem = add(VideoText.recordVideo, action: #selector(toggleVideo), to: menu)
        pauseItem = add("Пауза записи", action: #selector(togglePause), to: menu)
        clearItem = add("Очистить историю…", action: #selector(clearHistory), to: menu)
        whatsNewItem = add("Что нового", action: #selector(showWhatsNew), to: menu)
        let preferences = add("Настройки…", action: #selector(showSettings), to: menu)
        preferences.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        preferences.keyEquivalent = ","
        preferences.keyEquivalentModifierMask = [.command]
        loginItem = add("Запускать при входе", action: #selector(toggleLogin), to: menu)
        menu.addItem(.separator())
        add("Выход", action: #selector(quit), to: menu)
    }

    @discardableResult private func add(_ title: String, action: Selector, to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    func menuWillOpen(_ menu: NSMenu) { updateMenu() }

    private func updateMenu() {
        updateVideoIndicator()
        screenshotItem?.keyEquivalent = settings.screenshotHotkey.menuKeyEquivalent
        screenshotItem?.keyEquivalentModifierMask = settings.screenshotHotkey.menuModifierFlags
        let videoShortcut = ![settings.layoutCaseHotkey, settings.screenshotHotkey, settings.clipboardHotkey].contains(settings.videoHotkey)
        videoItem?.keyEquivalent = videoShortcut ? settings.videoHotkey.menuKeyEquivalent : ""
        videoItem?.keyEquivalentModifierMask = videoShortcut ? settings.videoHotkey.menuModifierFlags : []
        screenshotStateItem?.title = screenshots?.status ?? ""
        screenshotStateItem?.isHidden = screenshots?.status == nil
        layoutItem?.state = settings.layoutAutoSwitch ? .on : .off
        layoutStateItem?.title = layout?.status ?? ""
        layoutStateItem?.isHidden = layout?.status == nil
        let failure = recordingFailure ?? (clipboard?.recordingStopped == true ? "Буфер: запись остановлена — ошибка базы" : nil)
        stateItem?.title = failure ?? ""
        stateItem?.isHidden = failure == nil
        hotkeyStateItem?.title = recordingHotkey ? "Хоткей: запись сочетания" : "Хоткей \(settings.clipboardHotkey.displayString): не зарегистрирован — сочетание занято или ошибка"
        hotkeyStateItem?.isHidden = hotkeyRegistered && !recordingHotkey
        historyItem?.isEnabled = clipboard != nil
        pauseItem?.isEnabled = clipboard != nil
        historyItem?.keyEquivalent = settings.clipboardHotkey.menuKeyEquivalent
        historyItem?.keyEquivalentModifierMask = settings.clipboardHotkey.menuModifierFlags
        pauseItem?.state = settings.recordingPaused ? .on : .off
        loginItem?.state = LoginLaunchController.shared.isEnabled ? .on : .off
        whatsNewItem?.badge = whatsNew?.hasUnseen == true ? NSMenuItemBadge(string: "новое") : nil
        updateModuleVisibility(settings: settings)
    }

    private func updateModuleVisibility(settings: HomyakSettings) {
        historyItem?.isHidden = !settings.clipboardEnabled
        pauseItem?.isHidden = !settings.clipboardEnabled
        clearItem?.isHidden = !settings.clipboardEnabled
        screenshotItem?.isHidden = !settings.screenshotsEnabled
        videoItem?.isHidden = !settings.screenshotsEnabled
        layoutItem?.isHidden = !settings.layoutEnabled
        if !settings.clipboardEnabled {
            stateItem?.isHidden = true
            hotkeyStateItem?.isHidden = true
            historyItem?.keyEquivalent = ""
        }
        if !settings.screenshotsEnabled {
            screenshotStateItem?.isHidden = true
            screenshotItem?.keyEquivalent = ""
            videoItem?.keyEquivalent = ""
        }
        if !settings.layoutEnabled { layoutStateItem?.isHidden = true }
    }

    private func registerHotkey() {
        guard settings.clipboardEnabled, !recordingHotkey else { return }
        HotkeyCenter.shared.unregister(id: "clipboard.history")
        let combo = settings.clipboardHotkey
        let registered = HotkeyCenter.shared.register(id: "clipboard.history", combo: combo) { [weak self] in self?.clipboard?.showHistory() }
        hotkeyRegistered = registered
        clipboard?.registerSnippetHotkeys()
        updateMenu()
        let identifier = "\(combo.keyCode):\(combo.carbonModifiers)"
        if !registered && reportedConflicts.insert(identifier).inserted {
            DispatchQueue.main.async {
                let alert = NSAlert()
                alert.messageText = "Сочетание \(combo.displayString) занято другим приложением. Выберите другое в настройках."
                alert.runModal()
            }
        }
    }

    private lazy var videoStatusPresenter = VideoStatusItemPresenter { [weak self] state in
        guard let self, let statusItem = self.statusItem, let button = statusItem.button else { return }
        statusItem.length = NSStatusItem.squareLength
        button.attributedTitle = NSAttributedString(string: state.title)
        let image = NSImage(systemSymbolName: state.symbol, accessibilityDescription: "Хомяк")
        image?.isTemplate = state.isTemplate
        button.image = image.map { self.whatsNew?.hasUnseen == true ? Self.badged($0) : $0 }
        statusItem.menu = state.menuConnected ? self.statusMenu : nil
    }

    private func updateVideoIndicator() {
        videoStatusPresenter.update(screenshots?.videoIndicator ?? .idle)
    }

    private static func badged(_ symbol: NSImage) -> NSImage {
        let image = NSImage(size: symbol.size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current else { return false }
            let dark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let tint = NSImage.SymbolConfiguration(hierarchicalColor: dark ? .white : .black)
            (symbol.withSymbolConfiguration(tint) ?? symbol).draw(in: rect)
            let side: CGFloat = 6
            let dot = NSRect(x: rect.maxX - side, y: rect.maxY - side, width: side, height: side)
            context.compositingOperation = .clear
            NSBezierPath(ovalIn: dot.insetBy(dx: -1.25, dy: -1.25)).fill()
            context.compositingOperation = .sourceOver
            NSColor.controlAccentColor.setFill()
            NSBezierPath(ovalIn: dot).fill()
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = "Хомяк: есть новое"
        return image
    }

    @objc private func showWhatsNew() {
        if whatsNewWindow == nil {
            let version = whatsNew?.currentVersion ?? ""
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 560), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "Что нового в Хомяке"
            window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: 380, height: 300)
            window.contentView = WhatsNewView(releases: WhatsNewFeed.load(), currentVersion: version)
            window.center()
            whatsNewWindow = window
        }
        whatsNew?.markSeen()
        updateMenu()
        NSApp.activate(ignoringOtherApps: true)
        whatsNewWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func toggleVideo() { screenshots?.toggleVideo() }
    @objc private func showScreenshot() { screenshots?.captureArea() }
    @objc private func showHistory() { clipboard?.showHistory() }
    @objc private func toggleLayout() { settings.layoutAutoSwitch.toggle(); updateMenu() }
    @objc private func togglePause() { clipboard?.togglePause(); updateMenu() }

    @objc private func clearHistory() {
        let alert = NSAlert()
        alert.messageText = "Очистить историю буфера?"
        alert.informativeText = "Закреплённые записи останутся."
        alert.addButton(withTitle: "Очистить")
        alert.addButton(withTitle: "Отмена")
        if alert.runModal() == .alertFirstButtonReturn { clipboard?.clearHistory() }
    }

    @objc private func showSettings() {
        guard interfaceStarted else { return }
        openSettings()
    }

    private func openSettings(draft: SnippetDraft? = nil) {
        if settingsWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 386), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            window.title = "Настройки Хомяка"
            window.isReleasedWhenClosed = false
            window.contentView = SettingsView(settings: settings, clipboard: clipboard, clearHistory: { [weak self] in self?.clearHistory() })
            window.center()
            settingsWindow = window
        }
        if let draft { (settingsWindow?.contentView as? SettingsView)?.createSnippet(draft) }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func toggleLogin() {
        LoginLaunchController.shared.setEnabled(!LoginLaunchController.shared.isEnabled)
        updateMenu()
    }

    @objc private func quit() { NSApp.terminate(nil) }
}
