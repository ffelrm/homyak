import Foundation
import ClipboardModule

private struct SyntheticCopyLess {
    let root: URL

    init(at root: URL, version: String = "v2") throws {
        self.root = root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try write(["version": version], to: root.appendingPathComponent("Info.json"))
    }

    private func write(_ object: Any, to url: URL) throws {
        try JSONSerialization.data(withJSONObject: object).write(to: url)
    }

    @discardableResult func add(_ reps: [[Representation]], created: Double?, list: String = "__inbox__", source: String? = "test.copyless", order: Double = 0) throws -> URL {
        let directory = root.appendingPathComponent(list)
        let snapshots = directory.appendingPathComponent("Snapshots")
        try FileManager.default.createDirectory(at: snapshots, withIntermediateDirectories: true)
        try write(["name": list], to: directory.appendingPathComponent("Metadata.json"))
        let entry = snapshots.appendingPathComponent(UUID().uuidString + ".clsnapshot")
        try FileManager.default.createDirectory(at: entry, withIntermediateDirectories: true)
        var metadata: [String: Any] = ["allListOrder": order]
        if let created { metadata["creationDate"] = Date(timeIntervalSince1970: created).timeIntervalSinceReferenceDate }
        if let source { metadata["sourceAppBundleIdentifier"] = source }
        try write(metadata, to: entry.appendingPathComponent("Metadata.json"))
        try write(["items": reps.map { reps in ["flavors": reps.map { ["uti": $0.type, "data": $0.data.base64EncodedString()] }] }], to: entry.appendingPathComponent("Content.data"))
        return entry
    }

    @discardableResult func text(_ text: String, created: Double?, list: String = "__inbox__", source: String? = "test.copyless", extra: [Representation] = [], order: Double = 0) throws -> URL {
        try add([[Representation(type: "public.utf8-plain-text", data: Data(text.utf8))] + extra], created: created, list: list, source: source, order: order)
    }
}

private func copyLessOptions(retention: Int = 30, items: Int = 2000, budget: Int = 1024 * 1024 * 1024) -> CopyLessImportOptions {
    CopyLessImportOptions(excludedBundleIDs: ["test.excluded"], retentionDays: retention, maxItems: items, maxClipBytes: 1024 * 1024, maxHistoryBytes: budget)
}

func copyLessContentChecks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-copyless-\(UUID().uuidString).clarchive")
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = try SyntheticCopyLess(at: root)
    let now = 1_800_000_000.0
    try archive.text("newest", created: now - 10)
    try archive.text("oldest", created: now - 100)
    try archive.text("https://example.test/", created: now - 90)
    let png = try require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII="))
    try archive.add([[Representation(type: "public.png", data: png)]], created: now - 80)
    let files = ["file:///tmp/one.txt", "file:///tmp/two.txt"].map { [Representation(type: "public.file-url", data: Data($0.utf8))] }
    try archive.add(files, created: now - 70)
    let rich = [Representation(type: "public.rtf", data: Data("{\\rtf1 rich}".utf8)), Representation(type: "public.html", data: Data("<b>rich</b>".utf8))]
    try archive.text("rich", created: now - 60, extra: rich)
    try archive.text("duplicate", created: now - 50)
    try archive.text("duplicate", created: now - 40, list: "__favorite__")
    try archive.text("old favorite", created: now - 100 * 86400, list: "__favorite__")
    try archive.text("custom list", created: now - 30, list: "Work")
    let store = try makeStore()
    let report = try CopyLessImporter.run(at: root, store: store, options: copyLessOptions(), now: now)
    check(report.imported == 9)
    check(report.pinned == 2)
    let rows = try store.list()
    check(rows.count == 9)
    let oldest = try require(rows.first { $0.text == "oldest" })
    check(oldest.created == now - 100 && oldest.used == now - 100)
    check(oldest.source == "test.copyless")
    check(rows.filter { !$0.pinned }.map(\.used) == [now - 10, now - 30, now - 60, now - 70, now - 80, now - 90, now - 100])
    check(rows.first { $0.text == "https://example.test/" }?.kind == .url)
    let image = try require(rows.first { $0.kind == .image })
    check(try store.representations(id: image.id, now: now) == [[Representation(type: "public.png", data: png)]])
    let file = try require(rows.first { $0.kind == .files })
    check(try store.representations(id: file.id, now: now) == files)
    let richRow = try require(rows.first { $0.text == "rich" })
    let saved = try store.representations(id: richRow.id, now: now).flatMap { $0 }
    check(rich.allSatisfy { saved.contains($0) } && saved.count == 3)
    let duplicate = try require(rows.first { $0.text == "duplicate" })
    check(duplicate.pinned && duplicate.created == now - 50 && duplicate.used == now - 40)
    check(rows.first { $0.text == "old favorite" }?.expires == nil)
    _ = try CopyLessImporter.run(at: root, store: store, options: copyLessOptions(), now: now)
    check(try store.list().count == 9)
    check(FileManager.default.fileExists(atPath: root.path))
}

func copyLessProtectionChecks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-copyless-\(UUID().uuidString).clarchive")
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = try SyntheticCopyLess(at: root)
    let now = 1_800_000_000.0
    try archive.text("marker", created: now - 10, extra: [Representation(type: "org.nspasteboard.ConcealedType", data: Data())])
    try archive.text("excluded", created: now - 10, source: "test.excluded")
    let secret = "ghp_" + String(repeating: "x", count: 36)
    try archive.text(secret, created: now - 3600, list: "__favorite__")
    try archive.text(String(repeating: "a", count: 1024 * 1024 + 1), created: now - 10, list: "__favorite__")
    try archive.text("too old", created: now - 31 * 86400)
    let missing = try archive.text("missing", created: now - 10)
    try FileManager.default.removeItem(at: missing.appendingPathComponent("Content.data"))
    let json = try archive.text("bad json", created: now - 10)
    try Data("{".utf8).write(to: json.appendingPathComponent("Content.data"))
    let base64 = try archive.text("bad base64", created: now - 10)
    try Data(#"{"items":[{"flavors":[{"uti":"public.utf8-plain-text","data":"!!!"}]}]}"#.utf8).write(to: base64.appendingPathComponent("Content.data"))
    let metadata = try archive.text("bad metadata", created: now - 10)
    try FileManager.default.removeItem(at: metadata.appendingPathComponent("Metadata.json"))
    try archive.add([[Representation(type: "dyn.unsupported", data: Data([1]))]], created: now - 10)
    try archive.text(secret, created: now - 1800, list: "__favorite__")
    let urlSecret = "https://example.test/?token=synthetic"
    try archive.add([[Representation(type: "public.png", data: Data([1])), Representation(type: "public.url", data: Data(urlSecret.utf8))]], created: now - 900, list: "__favorite__")
    try archive.text("optional metadata", created: nil, source: nil)
    let store = try makeStore()
    let report = try CopyLessImporter.run(at: root, store: store, options: copyLessOptions(), now: now)
    check(report.imported == 2 && report.pinned == 0)
    check(report.markers == 1 && report.excludedSources == 1 && report.expiredSecrets == 1)
    check(report.tooLarge == 1 && report.tooOld == 1 && report.damaged == 6)
    let rows = try store.list()
    let key = try require(rows.first { $0.text == secret })
    check(key.created == now - 1800 && key.expires == now + 1800 && !key.pinned)
    check(rows.first { $0.text == urlSecret }?.expires == now + 2700)
    check(!rows.contains { $0.text == "optional metadata" })
    check(report.message.contains("2 записей, закреплено 0"))
    check(report.message.contains("повреждённые или неподдерживаемые — 6"))
    let existing = try makeStore()
    _ = try existing.upsert(require(classify(textSnapshot(secret))), source: nil, now: now - 30)
    _ = try CopyLessImporter.run(at: root, store: existing, options: copyLessOptions(), now: now)
    check(try existing.list().first { $0.text == secret }?.expires == now + 1800)
}

func copyLessFormatAndPruneChecks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-copyless-\(UUID().uuidString).clarchive")
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = try SyntheticCopyLess(at: root, version: "vFuture")
    let now = 1_800_000_000.0
    try archive.text("first", created: now - 10)
    let second = try archive.text("second", created: now - 5)
    try Data("{}".utf8).write(to: second.appendingPathComponent("Content.data"))
    let store = try makeStore()
    _ = try insert(store, "existing", now: now)
    do {
        _ = try CopyLessImporter.run(at: root, store: store, options: copyLessOptions(), now: now)
        check(false)
    } catch { check(error.localizedDescription == "Неизвестный формат архива CopyLess") }
    check(try store.list().map(\.text) == ["existing"])
    check(FileManager.default.fileExists(atPath: root.path))
    try FileManager.default.removeItem(at: second)
    _ = try CopyLessImporter.run(at: root, store: store, options: copyLessOptions(), now: now)
    check(try store.list().count == 2)
    try archive.text("pinned", created: now - 40 * 86400, list: "__favorite__")
    _ = try CopyLessImporter.run(at: root, store: store, options: copyLessOptions(items: 1, budget: 0), now: now)
    check(try store.list().map(\.text) == ["pinned"])
    do {
        _ = try CopyLessImporter.run(at: root.appendingPathComponent("missing"), store: store, options: copyLessOptions(), now: now)
        check(false)
    } catch { check(error.localizedDescription.hasPrefix("Не удалось открыть архив CopyLess:")) }
    check(try store.list().map(\.text) == ["pinned"])
}

func copyLessUnknownLayoutChecks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-copyless-\(UUID().uuidString).clarchive")
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = try SyntheticCopyLess(at: root, version: "vFuture")
    let store = try makeStore()
    let now = 1_800_000_000.0
    func reject() throws {
        do {
            _ = try CopyLessImporter.run(at: root, store: store, options: copyLessOptions(), now: now)
            check(false)
        } catch { check(error.localizedDescription == "Неизвестный формат архива CopyLess") }
        check(try store.list().isEmpty)
        check(FileManager.default.fileExists(atPath: root.path))
    }
    try reject()
    let entry = try archive.text("other layout", created: now - 10)
    try FileManager.default.moveItem(at: entry, to: entry.deletingPathExtension().appendingPathExtension("snapshot"))
    try reject()
    try FileManager.default.removeItem(at: entry.deletingPathExtension().appendingPathExtension("snapshot"))
    try Data([1]).write(to: root.appendingPathComponent("new-format.data"))
    try reject()
}

func copyLessPinCollisionChecks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-copyless-\(UUID().uuidString).clarchive")
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = try SyntheticCopyLess(at: root)
    let now = 1_800_000_000.0
    let secret = Representation(type: "public.url", data: Data("https://example.test/?token=synthetic".utf8))
    try archive.text("same", created: now - 100, list: "__favorite__")
    try archive.text("same", created: now - 50, extra: [secret])
    let store = try makeStore()
    let report = try CopyLessImporter.run(at: root, store: store, options: copyLessOptions(), now: now)
    check(report.imported == 1 && report.pinned == 0)
    check(try store.list().count == 1)
    check(try store.list().first?.pinned == false)
    check(try store.list().first?.expires == now + 3550)
    let otherStore = try makeStore()
    let classified = try require(classify(textSnapshot("same", extras: [secret])))
    _ = try otherStore.upsert(classified, source: nil, now: now - 40)
    let other = try CopyLessImporter.run(at: root, store: otherStore, options: copyLessOptions(), now: now)
    check(other.pinned == 0)
    check(try otherStore.list().first?.expires == now + 3550)
}

func copyLessCleanupChecks() throws {
    let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("homyak-home-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: home) }
    let inside = home.appendingPathComponent("Screenshots/.pult-import/CopyLess.clarchive")
    _ = try SyntheticCopyLess(at: inside)
    check(try CopyLessImporter.removeImportedArchive(at: inside, homeDirectory: home))
    check(!FileManager.default.fileExists(atPath: inside.deletingLastPathComponent().path))
    let outside = home.appendingPathComponent("Screenshots/.pult-import-other/CopyLess.clarchive")
    _ = try SyntheticCopyLess(at: outside)
    check(try !CopyLessImporter.removeImportedArchive(at: outside, homeDirectory: home))
    check(FileManager.default.fileExists(atPath: outside.path))
    let link = home.appendingPathComponent("Screenshots/.pult-import/link.clarchive")
    try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
    check(try !CopyLessImporter.removeImportedArchive(at: link, homeDirectory: home))
    check(FileManager.default.fileExists(atPath: outside.path))
    let sibling = home.appendingPathComponent("Screenshots/.pult-import/keep")
    try Data([1]).write(to: sibling)
    _ = try SyntheticCopyLess(at: inside)
    check(try CopyLessImporter.removeImportedArchive(at: inside, homeDirectory: home))
    check(FileManager.default.fileExists(atPath: sibling.path))
    check(try !CopyLessImporter.removeImportedArchive(at: outside, homeDirectory: nil))
}

func copyLessArchiveMergeChecks() throws {
    let now = 1_800_000_000.0
    for favorite in [false, true] {
        for alreadyPinned in [false, true] {
            for offset in [-100.0, 0, 100] {
                let root = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-copyless-\(UUID().uuidString).clarchive")
                defer { try? FileManager.default.removeItem(at: root) }
                let archive = try SyntheticCopyLess(at: root)
                let store = try makeStore()
                let rich = [Representation(type: "public.rtf", data: Data("{\\rtf1 fresh}".utf8)), Representation(type: "public.html", data: Data("<b>fresh</b>".utf8))]
                let live = try require(classify(textSnapshot("same", extras: rich)))
                let id = try store.upsert(live, source: "test.live", now: now)
                if alreadyPinned { try store.setPinned(id: id, true) }
                try archive.text("same", created: now + offset, list: favorite ? "__favorite__" : "__inbox__")
                for _ in 0..<2 {
                    let report = try CopyLessImporter.run(at: root, store: store, options: copyLessOptions(), now: now + 200)
                    let row = try require(store.list().first)
                    check(report.imported == 1 && row.id == id)
                    check(row.created == now && row.used == now + max(offset, 0))
                    check(row.pinned == (favorite || alreadyPinned))
                    check(row.source == (offset > 0 ? "test.copyless" : "test.live"))
                    let reps = try store.representations(id: id, now: now + 200).flatMap { $0 }
                    check(reps.count == (offset > 0 ? 1 : 3))
                    check(offset > 0 || rich.allSatisfy { reps.contains($0) })
                }
                try store.upsert(try require(classify(textSnapshot("older competitor"))), source: nil, now: now - 10)
                try store.prune(now: now + 200, retentionDays: 30, maxItems: 1)
                check(try store.list().contains { $0.id == id }, "import cannot make live record older during count pruning")
                try store.upsert(try require(classify(textSnapshot("older competitor"))), source: nil, now: now - 10)
                try store.prune(now: now + 200, retentionDays: 30, maxItems: 2000, maxBytes: live.bytes)
                check(try store.list().contains { $0.id == id }, "import cannot make live record older during byte pruning")
            }
        }
    }
}

func copyLessDateChecks() throws {
    let now = 1_800_000_000.0
    for secret in [false, true] {
        for invalid in ["missing", "string", "boolean", "null", "future"] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-copyless-\(UUID().uuidString).clarchive")
            defer { try? FileManager.default.removeItem(at: root) }
            let archive = try SyntheticCopyLess(at: root, version: secret ? "vFuture" : "v2")
            let text = secret ? "ghp_" + String(repeating: "d", count: 36) : "ordinary"
            let entry = try archive.text(text, created: invalid == "future" ? now + 301 : nil, list: "__favorite__")
            let metadata = entry.appendingPathComponent("Metadata.json")
            if invalid != "missing" && invalid != "future" {
                var object = try require(JSONSerialization.jsonObject(with: Data(contentsOf: metadata)) as? [String: Any])
                object["creationDate"] = invalid == "string" ? "123" : invalid == "boolean" ? true : NSNull()
                try JSONSerialization.data(withJSONObject: object).write(to: metadata)
            }
            try archive.text("valid neighbor", created: now - 1)
            let store = try makeStore()
            let report = try CopyLessImporter.run(at: root, store: store, options: copyLessOptions(), now: now)
            check(report.damaged == 1 && report.imported == 1 && report.expiredSecrets == 0)
            check(try store.list().map(\.text) == ["valid neighbor"], "invalid date is skipped while valid neighbor imports for compatible versions")
        }
    }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-copyless-\(UUID().uuidString).clarchive")
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = try SyntheticCopyLess(at: root)
    try archive.text("future boundary", created: now + 300)
    let store = try makeStore()
    let report = try CopyLessImporter.run(at: root, store: store, options: copyLessOptions(), now: now)
    check(report.damaged == 0 && report.imported == 1)
    check(try store.list().first?.created == now + 300)
}

func copyLessDiscardedSecretChecks() throws {
    let now = 1_800_000_000.0
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-copyless-\(UUID().uuidString).clarchive")
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = try SyntheticCopyLess(at: root)
    let secret = Representation(type: "public.url", data: Data("https://example.test/?token=synthetic".utf8))
    try archive.text("same", created: now - 3500, list: "__favorite__", extra: [secret])
    let store = try makeStore()
    let live = try require(classify(textSnapshot("same")))
    let id = try store.upsert(live, source: "test.live", now: now - 10)
    let report = try CopyLessImporter.run(at: root, store: store, options: copyLessOptions(), now: now)
    let row = try require(store.list().first)
    check(report.imported == 1 && row.id == id && row.used == now - 10)
    check(row.expires == nil && row.pinned && row.source == "test.live", "discarded archive secret cannot expire fresh ordinary content")
    check(try store.representations(id: id, now: now) == live.items.map(\.reps))
    try store.prune(now: now + 101, retentionDays: 30, maxItems: 2000)
    check(try store.list().count == 1)
}

func copyLessSecretMergeChecks() throws {
    let now = 1_800_000_000.0
    let token = "ghp_" + String(repeating: "m", count: 36)
    let otherToken = "ghp_" + String(repeating: "n", count: 36)
    for incomingNewer in [false, true] {
        for retained in ["ordinary", "same secret", "different secret", "rewrapped secret"] {
            for pinned in [false, true] {
                let root = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-copyless-\(UUID().uuidString).clarchive")
                defer { try? FileManager.default.removeItem(at: root) }
                let archive = try SyntheticCopyLess(at: root)
                let store = try makeStore()
                let older = now - 3500
                let newer = now - 10
                let secretRep = Representation(type: "public.url", data: Data(("https://example.test/?token=" + token).utf8))
                let differentRep = Representation(type: "public.url", data: Data(("https://example.test/?token=" + otherToken).utf8))
                let rewrappedRep = Representation(type: "public.url", data: Data(("https://example.test/?token=" + token + "#details").utf8))
                let ordinary = try require(classify(textSnapshot("same")))
                let sensitive = try require(classify(textSnapshot("same", extras: [secretRep])))
                let kept = retained == "ordinary" ? ordinary : retained == "same secret" ? sensitive : try require(classify(textSnapshot("same", extras: [retained == "rewrapped secret" ? rewrappedRep : differentRep])))
                let live = incomingNewer ? sensitive : kept
                let archived = incomingNewer ? kept : sensitive
                let id = try store.upsert(live, source: "test.live", now: incomingNewer ? older : newer)
                if pinned { try store.setPinned(id: id, true) }
                try archive.add(archived.items.map(\.reps), created: incomingNewer ? newer : older, list: "__favorite__")
                for _ in 0..<2 {
                    let report = try CopyLessImporter.run(at: root, store: store, options: copyLessOptions(), now: now)
                    let row = try require(store.list().first)
                    check(report.imported == 1 && row.id == id && row.used == newer)
                    check(row.pinned == (retained == "ordinary"))
                    let expires: Double? = retained == "ordinary" ? nil : older + 3600
                    check(row.expires == expires, "two secret-bearing copies always keep the earlier expiry, including changed surrounding text")
                    check(row.source == (incomingNewer ? "test.copyless" : "test.live"))
                    check(try store.representations(id: id, now: now).flatMap { $0 }.count == kept.items.flatMap(\.reps).count)
                }
                try store.prune(now: now + 100, retentionDays: 30, maxItems: 2000)
                check(try store.list().isEmpty == (retained != "ordinary"))
                if retained == "ordinary" {
                    try store.prune(now: now + 100, retentionDays: 30, maxItems: 0, maxBytes: 0)
                    check(try store.list().map(\.id) == [id], "retained ordinary favorite survives count and byte pruning")
                }
            }
        }
    }
    let store = try makeStore()
    let secret = try require(classify(textSnapshot(token)))
    let id = try store.upsert(secret, source: "test.live", now: now - 10)
    try store.mergeArchived(secret, source: "test.archive", created: now - 3500, favorite: true, importedAt: now)
    let row = try require(store.list().first)
    check(row.id == id && row.expires == now + 100 && row.used == now - 10 && !row.pinned)
    check(try store.representations(id: id, now: now + 99).isEmpty == false)
    check(try store.representations(id: id, now: now + 100).isEmpty)
    let futureID = try store.mergeArchived(secret, source: "test.future", created: now + 300, favorite: true, importedAt: now)
    check(futureID == id, "future creation date cannot delete a secret still valid at import time")
    check(try store.list().first?.expires == now + 100)
}

func copyLessFutureSecretChecks() throws {
    let now = 1_800_000_000.0
    for offset in [-1.0, 0, 1, 300, 301, 86400] {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-copyless-\(UUID().uuidString).clarchive")
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = try SyntheticCopyLess(at: root)
        let token = "ghp_" + String(repeating: "f", count: 36)
        try archive.text(token, created: now + offset, list: "__favorite__")
        let store = try makeStore()
        let report = try CopyLessImporter.run(at: root, store: store, options: copyLessOptions(), now: now)
        if offset > 300 {
            check(report.imported == 0 && report.damaged == 1 && report.expiredSecrets == 0)
            check(try store.list().isEmpty)
        } else {
            let row = try require(store.list().first)
            let expires = now + min(offset, 0) + 3600
            check(report.imported == 1 && report.damaged == 0)
            check(row.created == now + offset && row.expires == expires && !row.pinned)
            check(try store.representations(id: row.id, now: expires - 1).isEmpty == false)
            check(try store.representations(id: row.id, now: expires).isEmpty)
        }
    }
}

func copyLessUnknownContentChecks() throws {
    let now = 1_800_000_000.0
    for shape in ["empty list", "missing", "malformed", "valid"] {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("homyak-copyless-\(UUID().uuidString).clarchive")
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = try SyntheticCopyLess(at: root, version: "vFuture")
        let entry = try archive.text("invalid date", created: nil)
        let content = entry.appendingPathComponent("Content.data")
        switch shape {
        case "empty list": try FileManager.default.removeItem(at: entry)
        case "missing": try FileManager.default.removeItem(at: content)
        case "malformed": try Data("{}".utf8).write(to: content)
        default: break
        }
        let store = try makeStore()
        let id = try insert(store, "existing expired record", now: now - 40 * 86400)
        var succeeded = false
        do {
            let report = try CopyLessImporter.run(at: root, store: store, options: copyLessOptions(), now: now)
            succeeded = true
            check(shape == "valid" && report.imported == 0 && report.damaged == 1)
        } catch {
            check(shape != "valid" && error.localizedDescription == "Неизвестный формат архива CopyLess")
        }
        check(succeeded == (shape == "valid"))
        if !succeeded {
            check(try store.list().map(\.id) == [id], "unknown format fails before writes or pruning")
            check(FileManager.default.fileExists(atPath: root.path))
            check(shape == "empty list" || FileManager.default.fileExists(atPath: entry.path))
        }
    }
}
