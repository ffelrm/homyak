import Foundation
import ClipboardModule

func insert(_ store: ClipStore, _ text: String, now: Double) throws -> Int64 {
    let clip = try require(classify(textSnapshot(text)))
    return try store.upsert(clip, source: "test.app", now: now)
}

func upsertAndOrdering() throws {
    let store = try makeStore()
    let first = try insert(store, "one", now: 1)
    let second = try insert(store, "two", now: 2)
    check(try insert(store, "one", now: 3) == first)
    check(try store.list().count == 2)
    check(try store.list().first?.used == 3)
    try store.setPinned(id: second, true)
    check(try store.list().map(\.id) == [second, first])
    try store.touch(id: first, now: 4)
    check(try store.list().last?.used == 4)
    check(try store.list(limit: 1).count == 1)
}

func representationsAndCascade() throws {
    let store = try makeStore()
    let snapshot = Snapshot(items: [SnapshotItem(reps: [Representation(type: "public.file-url", data: Data("file:///tmp/a".utf8)), Representation(type: "public.utf8-plain-text", data: Data("a".utf8))]), SnapshotItem(reps: [Representation(type: "public.file-url", data: Data("file:///tmp/b".utf8)), Representation(type: "public.rtf", data: Data())])], sourceBundleID: nil)
    let clip = try require(classify(snapshot))
    let id = try store.upsert(clip, source: nil, now: 1)
    let reps = try store.representations(id: id)
    check(reps.count == 2)
    check(reps[0].first(where: { $0.type == "public.file-url" })?.data == Data("file:///tmp/a".utf8))
    check(reps[1].first(where: { $0.type == "public.rtf" })?.data == Data())
    try store.delete(id: id)
    check(try store.representations(id: id).isEmpty)
    check(try store.list().isEmpty)
}

func pruningAndClearing() throws {
    let store = try makeStore()
    let pinned = try insert(store, "pinned", now: 0)
    try store.setPinned(id: pinned, true)
    _ = try insert(store, "expired", now: 0)
    let fresh = try insert(store, "fresh", now: 200_000)
    try store.prune(now: 200_001, retentionDays: 1, maxItems: 100)
    check(try store.list().map(\.id) == [pinned, fresh])
    let newest = try insert(store, "newest", now: 200_002)
    try store.prune(now: 200_003, retentionDays: 30, maxItems: 2)
    check(try store.list().map(\.id) == [pinned, newest])
    try store.clearUnpinned()
    check(try store.list().map(\.id) == [pinned])
    try store.prune(now: 9_000_000, retentionDays: 1, maxItems: 0)
    check(try store.list().map(\.id) == [pinned])
}

func sqlTextAndUnicode() throws {
    let store = try makeStore()
    let value = "'); DROP TABLE clips;-- Привет\0end"
    _ = try insert(store, value, now: 1)
    check(try store.list().first?.text == value)
    _ = try insert(store, "still works", now: 2)
    check(try store.list().count == 2)
}
