import Foundation
import ClipboardModule

@MainActor func filteringAndSorting() throws {
    let store = try makeStore()
    let a = try insert(store, "Hello WORLD", now: 1)
    let b = try insert(store, "world hello again", now: 2)
    _ = try insert(store, "world only", now: 3)
    try store.setPinned(id: a, true)
    let model = HistoryModel(store: store)
    model.records = try store.list()
    model.query = "  WORLD hELLo  "
    check(model.filtered.map(\.id) == [b])
    expectEqual(model.matchingRecords(in: .pinned).map(\.id), [a])
    expectEqual(model.pinnedCount, 1)
    model.tab = .pinned
    expectEqual(model.filtered.map(\.id), [a])
    model.query = "absent"
    check(model.filtered.isEmpty)
    model.tab = .recent
    let long = try insert(store, "visible" + String(repeating: "x", count: 3993) + " hidden", now: 4)
    model.records = try store.list()
    model.query = "visible"
    try waitForHistorySearch(model)
    expectEqual(model.filtered.map(\.id), [long])
    model.query = "hidden"
    try waitForHistorySearch(model)
    expectEqual(model.filtered.map(\.id), [long])
}
