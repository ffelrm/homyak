import Foundation
import ClipboardModule
import HomyakCore
import BrathProtocol

private final class VideoCheckPasteboard: ClipboardWatchPasteboard {
    var count = 0
    private var data = Data()

    func setFileURL(_ url: URL) {
        data = Data(url.absoluteString.utf8)
        count += 1
    }

    func candidate() -> ClipboardReadCandidate {
        let data = data
        return ClipboardReadCandidate(types: [["public.file-url"]], boardTypes: ["public.file-url"]) { _, _ in data }
    }
}

@MainActor func videoHistoryChecks() throws {
    let suite = "local.pult.video-history.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = HomyakSettings(defaults: defaults)
    let store = try makeStore()
    let model = HistoryModel(store: store)
    let board = VideoCheckPasteboard()
    let hook = ClipboardHistoryHook()
    let quiet = QuietPasteboard()
    let shutdown = HistoryShutdown(schedule: { _, _ in }, deliver: { $0() })
    let queue = DispatchQueue(label: "HomyakChecks.video-history.brath")
    var events: [Notification.Name] = []
    let sender = BrathEventSender(post: { events.append($0) }, queue: queue)
    let watcher = ClipboardWatcher(settings: settings, model: model, board: board, quiet: quiet, historyHook: hook, shutdown: shutdown, now: { 100 }, wallNow: { 1_800_000_000 + Double(board.count) }, source: { "local.pult" }, enqueue: { $0() }, deliver: { $0() }, brathEvents: sender)
    defer { watcher.stop() }
    let url = URL(fileURLWithPath: "/tmp/shots/Video-2026-12-03-12-04-05.mp4")
    let url2 = url.deletingLastPathComponent().appendingPathComponent("Video-2026-12-03-12-04-06.mp4")
    let url3 = url.deletingLastPathComponent().appendingPathComponent("Video-2026-12-03-12-04-07.mp4")
    let url4 = url.deletingLastPathComponent().appendingPathComponent("Video-2026-12-03-12-04-08.mp4")
    func fileURLs() throws -> [[URL]] {
        try store.list().filter { $0.kind == .files }.map { row in
            try store.representations(id: row.id).flatMap { $0 }.compactMap { rep in
                guard rep.type == "public.file-url", let raw = String(data: rep.data, encoding: .utf8) else { return nil }
                return URL(string: raw)
            }
        }
    }

    check(!hook.captureFile(sourceBundleID: nil, changeCount: board.count + 1, url: url), "несовпадающий changeCount отклонён")
    board.setFileURL(url)
    check(hook.captureFile(sourceBundleID: nil, changeCount: board.count, url: url))
    expectEqual(try fileURLs(), [[url]])
    expectEqual(try store.list().first?.source, nil)
    expectEqual(try store.representations(id: try require(store.list().first).id), [[Representation(type: "public.file-url", data: Data(url.absoluteString.utf8))]])
    queue.sync {}
    expectEqual(events.filter { $0 == BrathEvent.copied.notificationName }.count, 0)
    hook.captureCurrent()
    watcher.poll()
    expectEqual(try store.list().count, 1)
    queue.sync {}
    expectEqual(events.count, 0)

    settings.recordingPaused = true
    board.setFileURL(url2)
    check(!hook.captureFile(sourceBundleID: nil, changeCount: board.count, url: url2))
    expectEqual(try store.list().count, 1)
    settings.recordingPaused = false
    hook.captureCurrent()
    expectEqual(try store.list().count, 1)

    settings.excludedBundleIDs = ["test.excluded"]
    board.setFileURL(url2)
    check(!hook.captureFile(sourceBundleID: "test.excluded", changeCount: board.count, url: url2))
    hook.captureCurrent()
    expectEqual(try store.list().count, 1)
    board.setFileURL(url2)
    check(quiet.begin())
    check(!hook.captureFile(sourceBundleID: nil, changeCount: board.count, url: url2))
    quiet.record(board.count)
    quiet.end()
    hook.captureCurrent()
    expectEqual(try store.list().count, 1)
    board.setFileURL(url2)
    quiet.record(board.count)
    check(!hook.captureFile(sourceBundleID: nil, changeCount: board.count, url: url2))
    expectEqual(try store.list().count, 1)

    board.setFileURL(url3)
    let operation = try require(shutdown.reserve())
    var drained = false
    shutdown.drain { drained = true }
    check(!shutdown.isAccepting && !drained)
    check(hook.captureFile(sourceBundleID: "test.allowed", changeCount: board.count, url: url3, operation: operation))
    expectEqual(try store.list().count, 2)
    expectEqual(try store.list().first?.source, "test.allowed")
    board.setFileURL(url4)
    check(!hook.captureFile(sourceBundleID: nil, changeCount: board.count, url: url4))
    check(!hook.captureFile(sourceBundleID: nil, changeCount: board.count, url: url4, operation: UUID()))
    shutdown.end(operation: operation)
    check(drained)
    check(!hook.captureFile(sourceBundleID: nil, changeCount: board.count, url: url4, operation: operation))
    expectEqual(try store.list().count, 2)
    queue.sync {}
    expectEqual(events.count, 0)
    watcher.stop()
    check(!hook.captureFile(sourceBundleID: nil, changeCount: board.count, url: url4))

    try videoHistoryQueuedChecks(url: url, replacement: url2)
    let emptyHook = ClipboardHistoryHook()
    check(!emptyHook.captureFile(sourceBundleID: nil, changeCount: 1, url: url))
    let old = emptyHook.registerOwnedFile { _, _, _, _ in false }
    let current = emptyHook.registerOwnedFile { _, _, _, _ in true }
    emptyHook.unregister(old)
    check(emptyHook.captureFile(sourceBundleID: nil, changeCount: 1, url: url))
    emptyHook.unregister(current)
    check(!emptyHook.captureFile(sourceBundleID: nil, changeCount: 1, url: url))
}

@MainActor private func videoHistoryQueuedChecks(url: URL, replacement: URL) throws {
    let suite = "local.pult.video-history-queued.\(UUID().uuidString)"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = try makeStore()
    let model = HistoryModel(store: store)
    let board = VideoCheckPasteboard()
    let hook = ClipboardHistoryHook()
    let quiet = QuietPasteboard()
    var jobs: [() -> Void] = []
    let watcher = ClipboardWatcher(settings: HomyakSettings(defaults: defaults), model: model, board: board, quiet: quiet, historyHook: hook, shutdown: HistoryShutdown(), now: { 100 }, wallNow: { 1_800_000_000 }, source: { "local.pult" }, enqueue: { jobs.append($0) }, deliver: { $0() })
    defer { watcher.stop() }
    board.setFileURL(url)
    check(!hook.captureFile(sourceBundleID: "test.origin", changeCount: board.count, url: url), "до завершения отложенной записи результат false")
    expectEqual(jobs.count, 1)
    board.setFileURL(replacement)
    check(quiet.begin())
    jobs.removeFirst()()
    quiet.end()
    let row = try require(store.list().first)
    expectEqual(row.kind, .files)
    expectEqual(row.source, "test.origin")
    expectEqual(try store.representations(id: row.id), [[Representation(type: "public.file-url", data: Data(url.absoluteString.utf8))]])
    board.setFileURL(replacement)
    _ = hook.captureFile(sourceBundleID: nil, changeCount: board.count, url: replacement)
    expectEqual(jobs.count, 1)
    watcher.stop()
    jobs.removeFirst()()
    expectEqual(try store.list().count, 1)
}
