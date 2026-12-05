import Foundation
import ClipboardModule

private func secondarySecretSnapshot(_ text: String, type: String = "public.utf8-plain-text", separateItem: Bool = true) -> Snapshot {
    let label = Representation(type: "public.utf8-plain-text", data: Data("label".utf8))
    let secondary = Representation(type: type, data: Data(text.utf8))
    let items = separateItem ? [SnapshotItem(reps: [label]), SnapshotItem(reps: [secondary])] : [SnapshotItem(reps: [label, secondary])]
    return Snapshot(items: items, sourceBundleID: nil)
}

func round5SecretRepresentations() throws {
    let token = "ghp_" + String(repeating: "r", count: 36)
    for type in ["public.utf8-plain-text", "public.url"] {
        for separateItem in [true, false] {
            if type == "public.utf8-plain-text" && !separateItem { continue }
            let store = try makeStore()
            let clip = try require(classify(secondarySecretSnapshot(token, type: type, separateItem: separateItem)))
            check(clip.text == "label")
            let id = try store.upsert(clip, source: nil, now: 100)
            let row = try require(store.list().first)
            check(row.expires == 3700 && !row.pinned)
            try store.setPinned(id: id, true)
            check(try store.list().first?.pinned == false)
            check(try store.representations(id: id, now: 3699).flatMap { $0 }.contains(where: { $0.type == type && $0.data == Data(token.utf8) }))
            check(try store.representations(id: id, now: 3700).isEmpty)
        }
    }
    let files = Snapshot(items: [SnapshotItem(reps: [Representation(type: "public.file-url", data: Data(("file:///tmp/" + token).utf8))])], sourceBundleID: nil)
    let store = try makeStore()
    try store.upsert(try require(classify(files)), source: nil, now: 100)
    check(try store.list().first?.expires == nil)
}

func round5SecretDuplicate() throws {
    let token = "ghp_" + String(repeating: "s", count: 36)
    for type in ["public.utf8-plain-text", "public.url"] {
        let store = try makeStore()
        let ordinary = try require(classify(textSnapshot("label")))
        let sensitive = try require(classify(secondarySecretSnapshot(token, type: type)))
        check(ordinary.hash == sensitive.hash)
        let id = try store.upsert(ordinary, source: nil, now: 100)
        try store.setPinned(id: id, true)
        check(try store.list().first?.expires == nil)
        check(try store.list().first?.pinned == true)
        check(try store.upsert(sensitive, source: nil, now: 200) == id)
        let converted = try require(store.list().first)
        check(converted.expires == 3800 && !converted.pinned && converted.created == 100 && converted.used == 200)
        check(converted.bytes == sensitive.bytes)
        check(try store.representations(id: id, now: 200).count == 2)
        check(try store.upsert(sensitive, source: nil, now: 300) == id)
        check(try store.list().first?.expires == 3800)
        try store.setPinned(id: id, true)
        check(try store.list().first?.pinned == false)
        try store.upsert(ordinary, source: nil, now: 400)
        check(try store.list().first?.expires == 3800)
        try store.upsert(sensitive, source: nil, now: 500)
        check(try store.list().first?.expires == 3800)
        try store.prune(now: 3800, retentionDays: 30, maxItems: 2000)
        check(try store.list().isEmpty)
    }
    let store = try makeStore()
    let sensitive = try require(classify(secondarySecretSnapshot(token)))
    let id = try store.upsert(sensitive, source: nil, now: 100)
    check(try store.upsert(sensitive, source: nil, now: 200) == id)
    check(try store.list().first?.expires == 3700)
}
