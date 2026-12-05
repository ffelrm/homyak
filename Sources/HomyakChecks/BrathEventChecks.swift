import Foundation
import BrathProtocol
import BrathCore
import ClipboardModule
import ScreenshotModule
import HomyakCore

func brathEventChecks() {
    expectEqual(BrathEvent.copied.notificationName.rawValue, "local.pult.brath.copied")
    expectEqual(Set(BrathEvent.allCases.map(\.notificationName.rawValue)).count, BrathEvent.allCases.count)
    let gate = DispatchSemaphore(value: 0)
    let sender = BrathEventSender(post: { _ in gate.wait() })
    let returned = DispatchSemaphore(value: 0)
    DispatchQueue.global().async { sender.send(.copied); returned.signal() }
    check(returned.wait(timeout: .now() + 1) == .success, "send не ждёт отправителя")
    gate.signal()
}

func brathEventBackpressureChecks() {
    let queue = DispatchQueue(label: "Проверка очереди Brath")
    let started = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let returned = DispatchSemaphore(value: 0)
    var events: [Notification.Name] = []
    let sender = BrathEventSender(post: { name in
        events.append(name)
        if events.count == 1 {
            started.signal()
            release.wait()
        }
    }, queue: queue)
    sender.send(.copied)
    check(started.wait(timeout: .now() + 1) == .success, "отправитель заблокирован")
    DispatchQueue.global().async {
        for index in 0..<100 {
            sender.send(BrathEvent.allCases[index % BrathEvent.allCases.count])
        }
        returned.signal()
    }
    check(returned.wait(timeout: .now() + 1) == .success, "все 100 вызовов send вернулись при заблокированной отправке")
    release.signal()
    queue.sync {}
    let expected = [BrathEvent.copied.notificationName] + (0..<8).map {
        BrathEvent.allCases[$0 % BrathEvent.allCases.count].notificationName
    }
    expectEqual(events, expected)
    sender.send(.snapped)
    queue.sync {}
    expectEqual(events.count, 10)
    expectEqual(events.last, BrathEvent.snapped.notificationName)
}

private final class BrathCheckPasteboard: ClipboardWatchPasteboard {
    var count = 0
    var text = "запись"
    func candidate() -> ClipboardReadCandidate {
        let data = Data(text.utf8)
        return ClipboardReadCandidate(types: [["public.utf8-plain-text"]], boardTypes: ["public.utf8-plain-text"]) { _, _ in data }
    }
}

@MainActor func brathEventIntegrationChecks() throws {
    let suite = "brath-events-\(UUID())"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = HomyakSettings(defaults: defaults)
    let queue = DispatchQueue(label: "Проверки событий Brath")
    var events: [Notification.Name] = []
    var postedOnMain = false
    let sender = BrathEventSender(post: { name in events.append(name); postedOnMain = postedOnMain || Thread.isMainThread }, queue: queue)
    let store = try makeStore()
    let model = HistoryModel(store: store)
    let board = BrathCheckPasteboard()
    let hook = ClipboardHistoryHook()
    let watcher = ClipboardWatcher(settings: settings, model: model, board: board, quiet: QuietPasteboard(), historyHook: hook, wallNow: { 1_800_000_000 }, source: { "brath.test" }, enqueue: { $0() }, deliver: { $0() }, brathEvents: sender)
    defer { watcher.stop() }
    board.count += 1; watcher.poll(); queue.sync {}
    expectEqual(events, [BrathEvent.copied.notificationName])
    check(!postedOnMain, "отправка выполняется вне главного потока")
    board.count += 1; watcher.poll(); queue.sync {}
    expectEqual(events.count, 2)
    settings.recordingPaused = true
    board.count += 1; watcher.poll(); queue.sync {}
    expectEqual(events.count, 2)
    settings.recordingPaused = false; settings.excludedBundleIDs = ["brath.test"]
    board.count += 1; watcher.poll(); queue.sync {}
    expectEqual(events.count, 2)
    settings.excludedBundleIDs = []; settings.maxHistoryMegabytes = 1
    board.text = String(repeating: "я", count: 600_000); board.count += 1; watcher.poll(); queue.sync {}
    expectEqual(events.count, 2)

    var succeeds = false
    let session = ShotSession(prepare: { Data([1]) }, copy: { _, _ in board.count += 1; return succeeds }, changeCount: { board.count }, contains: { _ in true }, captureHistory: { data, count in
        hook.captureScreenshot(sourceBundleID: "brath.test", changeCount: count, png: data, owned: true)
    }, brathEvents: sender)
    session.begin(); session.selected()
    check(session.copySelection()?.copied == false)
    queue.sync {}; expectEqual(events.count, 2)
    succeeds = true
    check(session.copySelection()?.copied == true)
    queue.sync {}; expectEqual(events.last, BrathEvent.snapped.notificationName)
    check(session.finish()?.copied == true)
    queue.sync {}
    expectEqual(Array(events.suffix(2)), [BrathEvent.snapped.notificationName, BrathEvent.snapped.notificationName])
    var reaction = BrathReactionGate()
    expectEqual(reaction.react(to: .snapped, at: 0), .squint)
    expectEqual(reaction.react(to: .copied, at: 1), .none)
}

@MainActor func brathDelayedScreenshotChecks() throws {
    let suite = "brath-delayed-screenshot-\(UUID())"
    let defaults = try require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = HomyakSettings(defaults: defaults)
    let queue = DispatchQueue(label: "Проверка отложенного снимка Brath")
    var events: [Notification.Name] = []
    let sender = BrathEventSender(post: { events.append($0) }, queue: queue)
    let store = try makeStore()
    let model = HistoryModel(store: store)
    let board = BrathCheckPasteboard()
    let hook = ClipboardHistoryHook()
    var clock: TimeInterval = 0
    var jobs: [() -> Void] = []
    let watcher = ClipboardWatcher(settings: settings, model: model, board: board, quiet: QuietPasteboard(), historyHook: hook, now: { clock }, wallNow: { 1_800_000_000 + clock }, source: { "brath.test" }, enqueue: { jobs.append($0) }, deliver: { $0() }, brathEvents: sender)
    defer { watcher.stop() }
    let session = ShotSession(prepare: { Data([1]) }, copy: { _, _ in board.count += 1; return true }, changeCount: { board.count }, contains: { _ in true }, captureAcceptedHistory: { data, count, operation in
        hook.captureScreenshot(sourceBundleID: "brath.test", changeCount: count, png: data, owned: true, operation: operation)
    }, brathEvents: sender)
    session.begin(); session.selected()
    check(session.finish()?.copied == true)
    queue.sync {}
    expectEqual(events, [BrathEvent.snapped.notificationName])
    expectEqual(jobs.count, 1)
    clock = 3
    guard !jobs.isEmpty else { return }
    jobs.removeFirst()()
    queue.sync {}
    expectEqual(try store.list().count, 1)
    expectEqual(events, [BrathEvent.snapped.notificationName])
    board.count += 1
    watcher.poll()
    expectEqual(jobs.count, 1)
    guard !jobs.isEmpty else { return }
    jobs.removeFirst()()
    queue.sync {}
    expectEqual(try store.list().count, 2)
    expectEqual(events, [BrathEvent.snapped.notificationName, BrathEvent.copied.notificationName])
}
