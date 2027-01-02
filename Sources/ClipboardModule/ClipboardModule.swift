import AppKit
import HomyakCore
import os

enum HistorySelection: Sendable { case clip(ClipRecord), snippet(Snippet) }

private struct PasteRequest: Sendable {
    let changeCount: Int
    let pid: Int32?
    let focus: PasteFocus
    let records: [ClipRecord]
    var expires: Double? { earliestExpiry(records.map(\.expires)) }
}

@MainActor public final class ClipboardModule {
    public let model: HistoryModel
    private let settings: HomyakSettings
    private let allowsGlobalHotkeys: Bool
    private let hotkeys: HotkeyCenter
    private let deferHotkeys: (@escaping () -> Void) -> Void
    public var onSnippetHotkeysChange: (() -> Void)?
    private var watcher: ClipboardWatcher?
    private let observesPasteboard: Bool
    private var stopped = false
    private var workActive = OSAllocatedUnfairLock(initialState: true)
    private var snippetHotkeyIDs: [String] = []
    private var recordingObserver: NSObjectProtocol?
    private var recordingHotkey = false
    public private(set) var snippetHotkeyErrors: [Int64: String] = [:]
    private var targetPID: Int32?
    private var targetFocus: PasteFocus = .unavailable
    private let actionQueue = DispatchQueue(label: "local.pult.clipboard.actions", qos: .userInitiated)
    public private(set) var recordingStopped = false
    public var onStatusChange: (() -> Void)?
    public var onCreateSnippet: ((SnippetDraft) -> Void)?
    public var isHistoryOpen: Bool { panel?.isVisible == true }
    private var panel: HistoryPanel?
    private var settingsObserver: NSObjectProtocol?
    private let logger = Logger(subsystem: "local.pult", category: "clipboard")

    public init(settings: HomyakSettings = .shared, store: ClipStore, workQueue: DispatchQueue = DispatchQueue(label: "local.pult.clipboard.work", qos: .userInitiated), allowsGlobalHotkeys: Bool = true, observesPasteboard: Bool = true, hotkeys: HotkeyCenter = .shared, deferHotkeys: @escaping (@escaping () -> Void) -> Void = { body in DispatchQueue.main.async { body() } }) {
        self.hotkeys = hotkeys; self.deferHotkeys = deferHotkeys
        self.allowsGlobalHotkeys = allowsGlobalHotkeys
        self.settings = settings
        let model = HistoryModel(store: store, workQueue: workQueue)
        self.model = model
        self.observesPasteboard = observesPasteboard
        let failure: () -> Void = { [weak self] in
            self?.recordingStopped = true
            self?.watcher?.stop()
            self?.onStatusChange?()
        }
        model.onSnippetsChange = { [weak self] in self?.registerSnippetHotkeys() }
        model.onFailure = failure
    }

    public func start(onReady: (() -> Void)? = nil) {
        guard settings.clipboardEnabled else { onReady?(); return }
        MainStallWatchdog.shared.start()
        guard settingsObserver == nil else { return }
        stopped = false
        workActive = OSAllocatedUnfairLock(initialState: true)
        recordingStopped = false
        if observesPasteboard {
            watcher = ClipboardWatcher(settings: settings, model: model)
            watcher?.onFailure = { [weak self] in
                self?.recordingStopped = true
                self?.watcher?.stop()
                self?.onStatusChange?()
            }
        }
        model.reloadSnippets(completion: onReady)
        recordingObserver = NotificationCenter.default.addObserver(forName: .homyakHotkeyRecordingChanged, object: nil, queue: .main) { [weak self] notification in
            let recording = notification.userInfo?["recording"] as? Bool ?? false
            MainActor.assumeIsolated { self?.recordingHotkey = recording; self?.registerSnippetHotkeys() }
        }
        watcher?.start()
        prune()
        settingsObserver = NotificationCenter.default.addObserver(forName: .homyakSettingsDidChange, object: settings, queue: .main) { [weak self] notification in
            let key = notification.userInfo?["key"] as? String
            if ["clipboardHotkey", "screenshotHotkey", "layoutCaseHotkey", "videoHotkey"].contains(key) {
                MainActor.assumeIsolated { self?.deferHotkeys { [weak self] in self?.registerSnippetHotkeys() } }
                return
            }
            guard key == "retentionDays" || key == "maxItems" || key == "maxHistoryMegabytes" else { return }
            MainActor.assumeIsolated { self?.prune() }
        }
    }

    public func stop() {
        stopped = true
        workActive.withLock { $0 = false }
        watcher?.stop()
        watcher = nil
        panel?.orderOut(nil)
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        if let recordingObserver { NotificationCenter.default.removeObserver(recordingObserver) }
        settingsObserver = nil
        recordingObserver = nil
        recordingHotkey = false
        for id in snippetHotkeyIDs { hotkeys.unregister(id: id) }
        snippetHotkeyIDs.removeAll()
        snippetHotkeyErrors.removeAll()
    }

    deinit {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        if let recordingObserver { NotificationCenter.default.removeObserver(recordingObserver) }
    }

    private func prune() {
        let retention = settings.retentionDays
        let maximum = settings.maxItems
        let budget = settings.maxHistoryMegabytes * 1024 * 1024
        model.mutate { [workActive] store in
            guard workActive.withLock({ $0 }) else { return }
            try store.prune(retentionDays: retention, maxItems: maximum, maxBytes: budget)
        }
    }

    public func showHistory() {
        guard !stopped, settings.clipboardEnabled else { return }
        MainStallWatchdog.shared.record(.history)
        let target = NSWorkspace.shared.frontmostApplication
        if !isHistoryOpen || targetPID != target?.processIdentifier {
            targetPID = target?.processIdentifier
            targetFocus = .capture(pid: targetPID)
        }
        if panel == nil {
            panel = HistoryPanel(model: model, settings: settings, paste: { [weak self] selection, textOnly in
                self?.paste(selection, textOnly: textOnly)
            }, snippet: { [weak self] snippet in
                guard let self else { return }
                self.pasteSnippet(snippet, expectedPID: self.targetPID, focus: self.targetFocus)
            }, action: { [weak self] action, record in
                self?.perform(action, record: record)
            }, createSnippet: { [weak self] draft in
                self?.onCreateSnippet?(draft)
            }, copy: { [weak self] selection in
                self?.paste(selection, textOnly: false, copyOnly: true)
            })
        }
        panel?.setPasteDestination(name: target?.localizedName, bundleID: target?.bundleIdentifier, icon: target?.icon)
        model.reload()
        panel?.setPasteFocus(targetFocus)
        panel?.show()
    }

    public func togglePause() { settings.recordingPaused.toggle() }

    public func importCopyLess(at archive: URL, completion: @escaping (String) -> Void) {
        let options = CopyLessImportOptions(excludedBundleIDs: Set(settings.excludedBundleIDs), retentionDays: settings.retentionDays, maxItems: settings.maxItems, maxClipBytes: settings.maxClipMegabytes * 1024 * 1024, maxHistoryBytes: settings.maxHistoryMegabytes * 1024 * 1024)
        let store = model.store
        model.workQueue.async { [weak self] in
            let message: String
            do {
                let report = try CopyLessImporter.run(at: archive, store: store, options: options)
                do {
                    try CopyLessImporter.removeImportedArchive(at: archive)
                    message = report.message
                } catch {
                    message = report.message + " Архив не удалось удалить: \(error.localizedDescription)"
                }
            } catch {
                message = error.localizedDescription
            }
            DispatchQueue.main.async {
                self?.model.reload()
                completion(message)
            }
        }
    }

    public var isPaused: Bool { settings.recordingPaused }
    public func clearHistory() { model.mutate { try $0.clearUnpinned() } }

    private func request(records: [ClipRecord], pid: Int32?, focus: PasteFocus) -> PasteRequest {
        PasteRequest(changeCount: NSPasteboard.general.changeCount, pid: pid, focus: focus, records: records)
    }

    private func cancelExpired(_ request: PasteRequest) -> Bool {
        let now = Date().timeIntervalSince1970
        let expired = request.records.filter { $0.expires.map { $0 <= now } ?? false }
        guard !expired.isEmpty else { return false }
        model.mutate { store in for record in expired { try store.deleteExpired(id: record.id, now: now) } }
        return true
    }

    private func paste(_ selection: [HistorySelection], textOnly: Bool, copyOnly: Bool = false) {
        guard !selection.isEmpty else { return }
        let records = selection.compactMap { value -> ClipRecord? in if case .clip(let record) = value { return record }; return nil }
        guard !textOnly || !records.contains(where: { $0.kind == .image }) else { return }
        let request = request(records: records, pid: copyOnly ? NSWorkspace.shared.frontmostApplication?.processIdentifier : targetPID, focus: targetFocus)
        panel?.orderOut(nil)
        let store = model.store
        model.workQueue.async { [weak self] in
            do {
                var output: [[Representation]] = []
                var texts: [String] = []
                var missing = false
                for value in selection {
                    switch value {
                    case .clip(let record):
                        let items = try store.representations(id: record.id)
                        if items.isEmpty { missing = true }
                        if selection.count == 1 && !textOnly { output = items }
                        else { texts.append(plainTextForPaste(kind: record.kind, text: record.text, items: items)) }
                    case .snippet(let snippet): texts.append(snippet.text)
                    }
                }
                if output.isEmpty { output = [[Representation(type: "public.utf8-plain-text", data: Data(joinedTexts(texts).utf8))]] }
                let prepared = output
                let unavailable = missing
                DispatchQueue.main.async {
                    guard let self, !self.cancelExpired(request), !unavailable else { return }
                    if self.write(prepared, request: request, copyOnly: copyOnly) {
                        self.model.mutate { store in for record in records { try store.touch(id: record.id) } }
                    }
                }
            } catch { Logger(subsystem: "local.pult", category: "clipboard").error("Clipboard store operation failed") }
        }
    }

    @discardableResult private func write(_ representations: [[Representation]], request: PasteRequest, copyOnly: Bool = false) -> Bool {
        guard !stopped, settings.clipboardEnabled else { return false }
        MainStallWatchdog.shared.record(copyOnly ? .copy : .paste)
        guard !cancelExpired(request) else { return false }
        let pasteboardItems = representations.map { reps in
            let item = NSPasteboardItem()
            for rep in reps { item.setData(rep.data, forType: NSPasteboard.PasteboardType(rep.type)) }
            return item
        }
        guard let first = pasteboardItems.first else { return false }
        first.setData(Data(), forType: NSPasteboard.PasteboardType(ownPasteboardType))
        let pasteboard = NSPasteboard.general
        guard !cancelExpired(request), shouldPaste(expectedChangeCount: request.changeCount, actualChangeCount: pasteboard.changeCount, expectedPID: request.pid, actualPID: NSWorkspace.shared.frontmostApplication?.processIdentifier, expires: request.expires) else { return false }
        pasteboard.clearContents()
        guard VideoHistoryFileAccess(settings: settings).withAccess(to: representations, { pasteboard.writeObjects(pasteboardItems) }) else {
            logger.error("Clipboard write failed")
            return false
        }
        if copyOnly || request.focus == .permissionRequired { return true }
        let expectedChangeCount = pasteboard.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self, logger] in
            guard let self, !self.stopped, self.settings.clipboardEnabled, !self.cancelExpired(request) else { return }
            guard !self.isHistoryOpen, request.focus.allowsPaste(current: .capture(pid: request.pid)) else {
                logger.notice("Paste cancelled: focus changed or could not be verified")
                return
            }
            guard shouldPaste(expectedChangeCount: expectedChangeCount, actualChangeCount: NSPasteboard.general.changeCount, expectedPID: request.pid, actualPID: NSWorkspace.shared.frontmostApplication?.processIdentifier, expires: request.expires) else {
                logger.notice("Paste cancelled: clipboard or foreground application changed")
                return
            }
            if !Paster.pasteCommandV() { logger.notice("Paste unavailable: Accessibility permission required; data remains in clipboard") }
        }
        return true
    }

    private func perform(_ action: ClipboardAction, record: ClipRecord) {
        let request = request(records: [record], pid: targetPID, focus: targetFocus)
        panel?.orderOut(nil)
        let store = model.store
        let maxBytes = settings.maxClipMegabytes * 1024 * 1024
        let actionQueue = actionQueue
        model.workQueue.async { [weak self] in
            do {
                let items = try store.representations(id: record.id)
                guard !items.isEmpty else {
                    DispatchQueue.main.async { _ = self?.cancelExpired(request) }
                    return
                }
                actionQueue.async {
                    do {
                        let text: String
                        switch action {
                        case .layout: text = correctedLayout(plainTextForPaste(kind: record.kind, text: record.text, items: items))
                        case .cleanLink: text = cleanedLinks(plainTextForPaste(kind: record.kind, text: record.text, items: items))
                        case .recognizeText: text = try recognizedText(items: items)
                        }
                        DispatchQueue.main.async {
                            guard let self, !self.cancelExpired(request), !text.isEmpty else { return }
                            let output = [[Representation(type: "public.utf8-plain-text", data: Data(text.utf8))]]
                            guard text.utf8.count <= maxBytes, self.write(output, request: request) else { return }
                            self.model.mutate { store in
                                if case .recognizeText = action {
                                    let snapshot = Snapshot(items: output.map { SnapshotItem(reps: $0) }, sourceBundleID: record.source)
                                    if let classified = classify(snapshot) { try store.upsert(classified, source: record.source) }
                                }
                                try store.touch(id: record.id)
                            }
                            self.prune()
                        }
                    } catch {
                        Logger(subsystem: "local.pult", category: "clipboard").error("Clipboard action failed")
                        DispatchQueue.main.async {
                            let alert = NSAlert()
                            alert.messageText = "Не удалось выполнить действие."
                            alert.runModal()
                        }
                    }
                }
            } catch { Logger(subsystem: "local.pult", category: "clipboard").error("Clipboard store operation failed") }
        }
    }

    public func saveSnippet(id: Int64?, title: String, text: String, hotkey: KeyCombo?, completion: @escaping (String?) -> Void) {
        guard !snippetHotkeyConflicts(hotkey, excluding: id, snippets: model.snippets, historyHotkey: settings.clipboardHotkey) else {
            let owner = hotkey == settings.clipboardHotkey ? "Окно истории" : "Сниппет «\(model.snippets.first { $0.id != id && $0.hotkey == hotkey }?.title ?? "")»"
            completion("Сочетание занято: \(owner)"); return
        }
        if let hotkey, let owner = settings.hotkeyOwner(of: hotkey, excluding: "snippet") {
            completion("Сочетание занято: \(owner)"); return
        }
        let store = model.store
        model.workQueue.async { [weak self] in
            do {
                _ = try store.saveSnippet(id: id, title: title, text: text, hotkey: hotkey)
                let snippets = try store.snippets()
                DispatchQueue.main.async { self?.model.snippets = snippets; completion(nil) }
            } catch { DispatchQueue.main.async { completion("Не удалось сохранить сниппет: сочетание занято или ошибка базы.") } }
        }
    }

    public func deleteSnippet(id: Int64) {
        let store = model.store
        model.workQueue.async { [weak self] in
            do {
                try store.deleteSnippet(id: id)
                let snippets = try store.snippets()
                DispatchQueue.main.async { self?.model.snippets = snippets }
            } catch { Logger(subsystem: "local.pult", category: "clipboard").error("Snippet operation failed") }
        }
    }

    public func registerSnippetHotkeys() {
        guard allowsGlobalHotkeys else { return }
        for id in snippetHotkeyIDs { hotkeys.unregister(id: id) }
        snippetHotkeyIDs.removeAll()
        snippetHotkeyErrors.removeAll()
        if !stopped && settings.clipboardEnabled && !recordingHotkey {
            for snippet in model.snippets {
                guard let combo = snippet.hotkey else { continue }
                let id = "clipboard.snippet.\(snippet.id)"
                if !hotkeys.register(id: id, combo: combo, handler: { [weak self] in
                    guard let self else { return }
                    let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
                    self.pasteSnippet(snippet, expectedPID: pid, focus: .capture(pid: pid))
                }) {
                    snippetHotkeyErrors[snippet.id] = "Сочетание \(combo.displayString) занято. Выберите другое."
                } else { snippetHotkeyIDs.append(id) }
            }
        }
        onSnippetHotkeysChange?()
        NotificationCenter.default.post(name: .homyakSnippetsDidChange, object: self)
    }

    private func pasteSnippet(_ snippet: Snippet, expectedPID: Int32?, focus: PasteFocus) {
        let request = request(records: [], pid: expectedPID, focus: focus)
        panel?.orderOut(nil)
        write([[Representation(type: "public.utf8-plain-text", data: Data(snippet.text.utf8))]], request: request)
    }

}

public extension Notification.Name { static let homyakSnippetsDidChange = Notification.Name("local.pult.snippetsChanged") }
