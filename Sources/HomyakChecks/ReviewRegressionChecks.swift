import Foundation
import ClipboardModule
import LayoutModule
import ScreenshotModule
import HomyakCore

private final class ReviewClock {
    var time = 0.0
    private var sequence = 0
    private var jobs: [(Double, Int, () -> Void)] = []
    func later(_ delay: Double, _ body: @escaping () -> Void) {
        sequence += 1
        jobs.append((time + delay, sequence, body))
    }
    func advance(to end: Double) {
        for _ in 0..<1000 {
            jobs.sort { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }
            guard let job = jobs.first, job.0 <= end else { time = end; return }
            jobs.removeFirst(); time = job.0; job.2()
        }
        check(false, "fake clock did not settle")
    }
}

private final class ReviewPasteboard: LayoutPasteboard, ClipboardWatchPasteboard {
    var count = 1
    var items: [[String: Data]] = [["public.utf8-plain-text": Data("saved secret".utf8), "org.nspasteboard.ConcealedType": Data(), "public.rtf": Data([1, 2, 3])]]
    var failedWrites = Set<Int>()
    var writes = 0
    var reads = 0
    var onRead: (() -> Void)?
    var onWrite: (() -> Void)?
    var extraBoardTypes = Set<String>()
    var hasOwnMarker: Bool { items.contains { $0[ownPasteboardType] != nil } }
    var text: String? { items.first?["public.utf8-plain-text"].flatMap { String(data: $0, encoding: .utf8) } }
    func requestText() -> String? { text }
    func copy(_ text: String, marker: String? = nil) {
        var item = ["public.utf8-plain-text": Data(text.utf8)]
        if let marker { item[marker] = Data() }
        items = [item]; count += 1
    }
    func selection() -> [[String: Data]]? { items }
    func write(_ items: [[String: Data]]) -> Bool {
        onWrite?()
        writes += 1; count += 1
        let success = !failedWrites.contains(writes)
        self.items = success ? items : []
        return success
    }
    func writeText(_ text: String) -> Bool {
        write([["public.utf8-plain-text": Data(text.utf8), "org.nspasteboard.TransientType": Data()]])
    }
    func candidate() -> ClipboardReadCandidate {
        let captured = items
        return ClipboardReadCandidate(types: captured.map { Array($0.keys) }, boardTypes: Set(captured.flatMap { $0.keys }).union(extraBoardTypes)) { [self] index, type in
            reads += 1; onRead?()
            return captured[index][type]
        }
    }
}

func reviewSelectionRegressions() {
    for delay in [0.0, 0.6, 1.99, 2.1] {
        let board = ReviewPasteboard()
        let clock = ReviewClock()
        let quiet = QuietPasteboard()
        let transaction = LayoutSelection(board: board, quiet: quiet, later: clock.later, now: { clock.time }, read: { work, done in done(work()) })
        var completed = 0
        var received: String?
        transaction.run(valid: { true }, send: { code in
            if code == 8 { board.copy("selected") }
            if code == 9 {
                clock.later(0.02) { check(board.requestText() == "SELECTED", "unrelated first reader sees transformed text") }
                clock.later(delay) { received = board.requestText() }
            }
            return true
        }, transform: { $0.uppercased() }, pasted: {}, completion: { completed += 1 })
        clock.advance(to: 0.35)
        if delay > 0.35 { check(board.text == "SELECTED", "old secret cannot replace unread selection") }
        clock.advance(to: 2.5)
        check(received == "SELECTED", "recipient always reads converted selection")
        check(completed == 1, "selection completes once without waiting for readers")
        check(board.text == "SELECTED" && board.writes == 1, "every reader leaves transformed text in clipboard")
        check(board.items.first?["org.nspasteboard.TransientType"] != nil)
        check(quiet.shouldSkip(board.count), "temporary text/restoration excluded from history")
        board.copy("external")
        check(!quiet.shouldSkip(board.count), "next user copy remains eligible")
    }
    do {
        let board = ReviewPasteboard()
        let clock = ReviewClock()
        let quiet = QuietPasteboard()
        var completed = 0
        LayoutSelection(board: board, quiet: quiet, later: clock.later, now: { clock.time }, read: { work, done in done(work()) }).run(valid: { true }, send: { code in
            if code == 8 { board.copy("selected") }
            return true
        }, transform: { $0.uppercased() }, pasted: {}, completion: { completed += 1 })
        clock.advance(to: 3)
        check(completed == 1 && board.text == "SELECTED", "client that never reads keeps transformed clipboard")
        check(quiet.shouldSkip(board.count), "unread transformed clipboard never enters history")
        check(board.requestText() == "SELECTED")
        clock.advance(to: 4)
        check(board.text == "SELECTED", "reader after completion cannot restore secret")
    }
    do {
        let board = ReviewPasteboard()
        board.failedWrites = [1]
        let clock = ReviewClock()
        let quiet = QuietPasteboard()
        var sent: [UInt16] = []
        var completed = 0
        LayoutSelection(board: board, quiet: quiet, later: clock.later, now: { clock.time }, read: { work, done in done(work()) }).run(valid: { true }, send: { code in
            sent.append(code)
            if code == 8 { board.copy("selected") }
            return true
        }, transform: { $0.uppercased() }, pasted: {}, completion: { completed += 1 })
        clock.advance(to: 0.25)
        check(completed == 1 && board.writes == 1 && sent == [8], "failed write never pastes or retries restoration")
        board.failedWrites = []
        LayoutSelection(board: board, quiet: quiet, later: clock.later, now: { clock.time }, read: { work, done in done(work()) }).run(valid: { true }, send: { code in
            if code == 8 { board.copy("next") }
            return true
        }, transform: { $0.uppercased() }, pasted: {}, completion: { completed += 1 })
        clock.advance(to: 0.5)
        check(completed == 2 && board.text == "NEXT", "failed write does not block next operation")
    }
    for cancelled in [false, true] {
        for delay in [0.26, 0.7, 1.65] {
            let board = ReviewPasteboard()
            let saved = board.items
            let clock = ReviewClock()
            let quiet = QuietPasteboard()
            var valid = true
            var sent: [UInt16] = []
            var completed = 0
            LayoutSelection(board: board, quiet: quiet, later: clock.later, now: { clock.time }, read: { work, done in done(work()) }).run(valid: { valid }, send: { code in
                sent.append(code)
                if code == 8 {
                    clock.later(delay) { board.copy("late private selection") }
                    if cancelled { valid = false }
                }
                return true
            }, transform: { $0.uppercased() }, pasted: {}, completion: { completed += 1 })
            clock.advance(to: 0.25)
            check(completed == 1 && board.items == saved && board.writes == 0, "timeout never rewrites clipboard or waits for quarantine")
            clock.advance(to: 2)
            check(board.text == "late private selection" && board.writes == 0 && sent == [8])
            check(!quiet.shouldSkip(board.count), "late copy is not captured by a quarantine")
        }
    }
    for marker in sensitivePasteboardTypes {
        let board = ReviewPasteboard()
        let clock = ReviewClock()
        var sent: [UInt16] = []
        LayoutSelection(board: board, quiet: QuietPasteboard(), later: clock.later, now: { clock.time }, read: { work, done in done(work()) }).run(valid: { true }, send: { code in
            sent.append(code); if code == 8 { board.copy("private", marker: marker) }; return true
        }, transform: { _ in check(false, "protected selection must not be transformed"); return "" }, pasted: {}, completion: {})
        clock.advance(to: 3)
        check(sent == [8], "every history protection marker blocks layout paste")
        check(board.text == "private" && board.writes == 0, "rejected selection never rewrites clipboard")
    }
    for externalAt in [0.03, 0.08] {
        let board = ReviewPasteboard()
        let clock = ReviewClock()
        let quiet = QuietPasteboard()
        board.failedWrites = [3]
        let transaction = LayoutSelection(board: board, quiet: quiet, later: clock.later, now: { clock.time }, read: { work, done in done(work()) })
        transaction.run(valid: { true }, send: { code in
            if code == 8 { board.copy("selected") }
            if code == 9 { _ = board.requestText() }
            return true
        }, transform: { $0.uppercased() }, pasted: {}, completion: {})
        clock.later(externalAt) { board.copy("external") }
        clock.advance(to: 3)
        check(board.text == "external", "external clipboard preserved after paste")
        check(!quiet.shouldSkip(board.count), "external copy is not marked as layout output")
    }
}

@MainActor func reviewWatcherRegressions() throws {
    let suite = "HomyakChecks.watcher.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = HomyakSettings(defaults: defaults)
    for phase in ["poll", "queued", "reading"] {
        let board = ReviewPasteboard()
        let quiet = QuietPasteboard()
        let clock = ReviewClock()
        let store = try makeStore()
        let model = HistoryModel(store: store)
        var jobs: [() -> Void] = []
        let watcher = ClipboardWatcher(settings: settings, model: model, board: board, quiet: quiet, now: { clock.time }, source: { "test.app" }, enqueue: { jobs.append($0) }, deliver: { $0() })
        board.copy("user copy \(phase)")
        if phase == "poll" { check(quiet.begin()) }
        if phase == "reading" { board.onRead = { board.onRead = nil; check(quiet.begin()) } }
        watcher.poll()
        if phase == "queued" { check(quiet.begin()) }
        while !jobs.isEmpty { jobs.removeFirst()() }
        check(try store.list().isEmpty, "quiet window defers user copy during \(phase)")
        quiet.end()
        watcher.poll()
        while !jobs.isEmpty { jobs.removeFirst()() }
        check(try store.list().map(\.text) == ["user copy \(phase)"], "same changeCount is retried after quiet during \(phase)")
        let reads = board.reads
        watcher.poll()
        check(jobs.isEmpty && board.reads == reads, "processed count is not reread")
        check(quiet.begin())
        board.copy("temporary")
        quiet.record(board.count)
        quiet.end()
        clock.advance(to: 2)
        watcher.poll()
        while !jobs.isEmpty { jobs.removeFirst()() }
        check(try store.list().count == 1, "layout output never enters history")
    }
}

@MainActor func reviewHotkeyRegressions() throws {
    var registrations = 0
    var removals = 0
    let center = HotkeyCenter(register: { _ in registrations += 1; return true }, unregister: { _ in removals += 1 })
    let combo = KeyCombo(keyCode: 6, carbonModifiers: 256)
    check(center.register(id: "first", combo: combo, handler: {}))
    check(!center.register(id: "second", combo: combo, handler: {}), "first owner wins even if OS accepts duplicate registrations")
    check(registrations == 1)
    check(center.register(id: "first", combo: combo, handler: {}), "same owner can refresh registration")
    check(registrations == 2 && removals == 1)
    center.unregister(id: "first")
    check(center.register(id: "second", combo: combo, handler: {}))
    for key in ["screenshotHotkey", "layoutCaseHotkey", "videoHotkey"] {
        let suite = "HomyakChecks.hotkeys.\(UUID().uuidString)"
        let defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = HomyakSettings(defaults: defaults)
        let hotkeys = HotkeyCenter(register: { _ in true }, unregister: { _ in })
        let store = try makeStore()
        let moduleCombo = key == "screenshotHotkey" ? settings.screenshotHotkey : key == "videoHotkey" ? settings.videoHotkey : settings.layoutCaseHotkey
        let id = try store.saveSnippet(id: nil, title: "Existing", text: "text", hotkey: moduleCombo)
        let clock = ReviewClock()
        let clipboard = ClipboardModule(settings: settings, store: store, observesPasteboard: false, hotkeys: hotkeys, deferHotkeys: { clock.later(0, $0) })
        let shots = ScreenshotModule(settings: settings, hotkeys: hotkeys)
        let layout = LayoutModule(settings: settings, hotkeys: hotkeys)
        clipboard.onSnippetHotkeysChange = { shots.retryHotkey(); layout.retryHotkey() }
        check(hotkeys.register(id: "clipboard.history", combo: settings.clipboardHotkey, handler: {}))
        clipboard.model.snippets = try store.snippets()
        check(clipboard.snippetHotkeyErrors.isEmpty, "existing snippet registers before new modules")
        check(!hotkeys.register(id: "probe", combo: moduleCombo, handler: {}), "existing snippet keeps module combination")
        if key == "screenshotHotkey" || key == "videoHotkey" { check(shots.status?.contains("занят") == true) }
        else { check(layout.status?.contains("занято") == true) }
        clipboard.model.snippets = []
        check(!hotkeys.register(id: "probe", combo: moduleCombo, handler: {}), "previously blocked module retries when snippet releases combination")
        clipboard.model.snippets = try store.snippets()
        check(clipboard.snippetHotkeyErrors[id] != nil, "newer snippet loses to an already registered module")
        clipboard.start()
        let free = KeyCombo(keyCode: 29, carbonModifiers: 512)
        if key == "screenshotHotkey" {
            settings.screenshotHotkey = free
            shots.refreshHotkey()
        } else if key == "videoHotkey" {
            settings.videoHotkey = free
            shots.refreshHotkey()
        } else {
            settings.layoutCaseHotkey = free
            layout.refreshHotkey()
        }
        clock.advance(to: 0)
        check(clipboard.snippetHotkeyErrors[id] == nil, "module setting change re-registers earlier losing snippet")
        check(!hotkeys.register(id: "new module probe", combo: free, handler: {}), "module claims its new combination")
        check(!hotkeys.register(id: "probe", combo: moduleCombo, handler: {}), "freed module combination now belongs to snippet")
        let other = KeyCombo(keyCode: 28, carbonModifiers: 512)
        _ = try store.saveSnippet(id: id, title: "Moved", text: "text", hotkey: other)
        clipboard.model.snippets = try store.snippets()
        check(hotkeys.register(id: "probe", combo: moduleCombo, handler: {}), "changing snippet combination releases old ownership")
    }
}

@MainActor func reviewSnippetSaveConflicts() throws {
    let suite = "HomyakChecks.snippet.save.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = HomyakSettings(defaults: defaults)
    let store = try makeStore()
    let hotkeys = HotkeyCenter(register: { _ in true }, unregister: { _ in })
    let clipboard = ClipboardModule(settings: settings, store: store, observesPasteboard: false, hotkeys: hotkeys)
    let own = KeyCombo(keyCode: 28, carbonModifiers: 512)
    let other = KeyCombo(keyCode: 29, carbonModifiers: 512)
    let id = try store.saveSnippet(title: "Editing", text: "original", hotkey: own)
    _ = try store.saveSnippet(title: "Other", text: "other", hotkey: other)
    clipboard.model.snippets = try store.snippets()
    let original = try store.snippets()
    let conflicts = [(settings.clipboardHotkey, "Окно истории"), (settings.screenshotHotkey, "Снимок области"), (settings.layoutCaseHotkey, "Смена регистра"), (other, "Сниппет «Other»")]
    for editing in [false, true] {
        for (combo, owner) in conflicts {
            var message: String?
            var called = false
            clipboard.saveSnippet(id: editing ? id : nil, title: "Rejected", text: "rejected", hotkey: combo) { message = $0; called = true }
            check(called && message == "Сочетание занято: \(owner)")
            check(try store.snippets() == original, "conflicting create and edit leave database unchanged")
        }
    }
    let restartedHotkeys = HotkeyCenter(register: { _ in true }, unregister: { _ in })
    let restarted = ClipboardModule(settings: settings, store: store, observesPasteboard: false, hotkeys: restartedHotkeys)
    restarted.model.snippets = try store.snippets()
    for (combo, _) in conflicts.prefix(3) {
        check(restartedHotkeys.register(id: "module.\(combo.keyCode)", combo: combo, handler: {}), "rejected snippet cannot take module hotkey after restart")
    }
    for hotkey in [own, nil] {
        var done = false
        var error: String?
        clipboard.saveSnippet(id: id, title: "Accepted", text: "updated", hotkey: hotkey) { error = $0; done = true }
        let deadline = Date().addingTimeInterval(2)
        while !done && Date() < deadline { _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
        check(done && error == nil, "same snippet hotkey and empty hotkey remain valid")
        check(try store.snippets().first { $0.id == id }?.hotkey == hotkey)
    }
}

@MainActor func selectionHistoryCaptureChecks() throws {
    let modes = ["fresh", "initial", "pending", "delayed delivery", "processed", "paused", "resumed", "excluded", "allowed source", "stopped", "secret", "processed secret", "expired secret", "oversize", "quiet count", "quiet active", "board marker", "changed during capture"] + sensitivePasteboardTypes
    for mode in modes {
        let suite = "HomyakChecks.capture.\(UUID().uuidString)"
        let defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = HomyakSettings(defaults: defaults)
        settings.recordingPaused = ["paused", "resumed"].contains(mode)
        settings.excludedBundleIDs = ["test.excluded"]
        settings.maxClipMegabytes = 1
        let store = try makeStore()
        let model = HistoryModel(store: store)
        let board = ReviewPasteboard()
        let clock = ReviewClock()
        let quiet = QuietPasteboard()
        let historyHook = ClipboardHistoryHook()
        let timestamp = 1_800_000_000.0
        var wallTime = timestamp
        var currentSource: String? = ["excluded", "allowed source"].contains(mode) ? "test.excluded" : "test.app"
        var jobs: [() -> Void] = []
        var deliveries: [() -> Void] = []
        if mode == "initial" { board.copy("original") }
        let watcher = ClipboardWatcher(settings: settings, model: model, board: board, quiet: quiet, historyHook: historyHook, now: { clock.time }, wallNow: { wallTime }, source: { currentSource }, enqueue: { jobs.append($0) }, deliver: { body in
            if mode == "delayed delivery" { deliveries.append(body) }
            else { body() }
        })
        defer { watcher.stop() }
        if mode != "initial" {
            board.copy(["secret", "processed secret", "expired secret"].contains(mode) ? "ghp_" + String(repeating: "c", count: 36) : mode == "oversize" ? String(repeating: "x", count: 1024 * 1024 + 1) : "original", marker: sensitivePasteboardTypes.contains(mode) ? mode : nil)
        }
        if mode == "board marker" { board.extraBoardTypes = ["org.nspasteboard.ConcealedType"] }
        let original = try require(board.text)
        if mode == "quiet count" { quiet.record(board.count) }
        if mode == "quiet active" { check(quiet.begin()) }
        if mode == "stopped" { watcher.stop() }
        if ["pending", "delayed delivery", "processed", "processed secret", "expired secret", "resumed", "allowed source"].contains(mode) {
            watcher.poll()
            if mode != "pending" { while !jobs.isEmpty { jobs.removeFirst()() } }
        }
        if ["processed", "processed secret", "resumed", "allowed source"].contains(mode) {
            if ["resumed", "allowed source"].contains(mode) { check(try store.list().isEmpty) }
            settings.recordingPaused = false
            currentSource = "test.app"
            clock.advance(to: 2)
            wallTime += 2
        }
        if mode == "expired secret" {
            check(try store.list().first?.expires == timestamp + 3600)
            clock.advance(to: 3601)
            wallTime += 3601
            watcher.poll()
            while !jobs.isEmpty { jobs.removeFirst()() }
            check(try store.list().isEmpty && model.records.isEmpty, "secret expires before the hook without a new copy")
        }
        let recordsExpected = ["fresh", "pending", "delayed delivery", "processed", "secret", "processed secret"].contains(mode)
        let readsBeforeHook = board.reads
        board.onWrite = {
            guard board.writes == 0 else { return }
            let savedTexts = try? store.list().map(\.text)
            check(savedTexts == (recordsExpected ? [original] : []), "current clipboard processed before marker for \(mode)")
            check(model.records.map(\.text) == (recordsExpected ? [original] : []), "history model is updated before selection for \(mode)")
            if ["initial", "processed", "processed secret", "resumed", "allowed source", "expired secret"].contains(mode) {
                check(board.reads == readsBeforeHook, "hook never rereads initial or already processed changeCount for \(mode)")
            }
        }
        if mode == "changed during capture" { board.onRead = { board.onRead = nil; board.copy("external") } }
        var completed = 0
        var sent: [UInt16] = []
        LayoutSelection(board: board, quiet: quiet, historyHook: historyHook, later: clock.later, now: { clock.time }, read: { work, done in done(work()) }).run(valid: { true }, send: { code in
            sent.append(code)
            if code == 8 {
                let savedTexts = try? store.list().map(\.text)
                check(savedTexts == (recordsExpected ? [original] : []), "previously captured history survives selection")
                board.extraBoardTypes = []
                board.copy("selected")
            }
            return true
        }, transform: { $0.uppercased() }, pasted: {}, completion: { completed += 1 })
        while !jobs.isEmpty { jobs.removeFirst()() }
        while !deliveries.isEmpty { deliveries.removeFirst()() }
        clock.advance(to: clock.time + 3)
        if mode == "quiet active" { quiet.end() }
        while !jobs.isEmpty { jobs.removeFirst()() }
        while !deliveries.isEmpty { deliveries.removeFirst()() }
        if !["quiet active", "changed during capture"].contains(mode) { watcher.poll() }
        while !jobs.isEmpty { jobs.removeFirst()() }
        while !deliveries.isEmpty { deliveries.removeFirst()() }
        let rows = try store.list()
        check(completed == 1)
        check(sent == (["quiet active", "changed during capture"].contains(mode) ? [] : [8, 9]))
        if mode == "changed during capture" { check(board.text == "external" && board.writes == 0) }
        check(rows.map(\.text) == (recordsExpected ? [original] : []), "only eligible original contents are preserved for \(mode)")
        check(model.records.map(\.text) == rows.map(\.text), "stale poll delivery cannot overwrite captured history for \(mode)")
        if mode == "processed" { check(rows.first?.used == timestamp, "hook does not update an already processed copy") }
        if ["secret", "processed secret"].contains(mode) {
            let row = try require(rows.first)
            check(row.expires == timestamp + 3600 && !row.pinned)
            check(try store.representations(id: row.id, now: timestamp + 3600).isEmpty)
        }
    }
}
