import Foundation
import HomyakCore
import CryptoKit
import ImageIO

public struct Representation: Equatable, Sendable {
    public var type: String
    public var data: Data

    public init(type: String, data: Data) {
        self.type = type
        self.data = data
    }
}

public struct SnapshotItem: Equatable, Sendable {
    public var reps: [Representation]

    public init(reps: [Representation]) { self.reps = reps }
}

public struct Snapshot: Equatable, Sendable {
    public var items: [SnapshotItem]
    public var sourceBundleID: String?

    public init(items: [SnapshotItem], sourceBundleID: String?) {
        self.items = items
        self.sourceBundleID = sourceBundleID
    }
}

public enum SkipReason: Error, Equatable {
    case marker(String)
    case excludedSource
    case tooLarge
}

public enum ClipKind: String, Sendable {
    case text, url, image, files
}

public struct Classified: Sendable {
    public let kind: ClipKind
    public let text: String
    public let hash: String
    public let bytes: Int
    public let items: [SnapshotItem]
}

public let allowedPasteboardTypes: Set<String> = ["public.utf8-plain-text", "public.rtf", "public.html", "public.file-url", "public.url", "public.png", "public.tiff"]

public func skipReason(types: Set<String>, sourceBundleID: String?, excluded: Set<String>) -> SkipReason? {
    for marker in sensitivePasteboardTypes {
        if types.contains(marker) { return .marker(marker) }
    }
    if let sourceBundleID, excluded.contains(sourceBundleID) { return .excludedSource }
    return nil
}

private func storable(_ snapshot: Snapshot) -> Snapshot {
    Snapshot(items: snapshot.items.map { item in
        var seen = Set<String>()
        return SnapshotItem(reps: item.reps.filter {
            allowedPasteboardTypes.contains($0.type) && seen.insert($0.type).inserted
        })
    }.filter { !$0.reps.isEmpty }, sourceBundleID: snapshot.sourceBundleID)
}

private func primary(_ snapshot: Snapshot) -> (ClipKind, String, [SnapshotItem])? {
    let files = snapshot.items.map { SnapshotItem(reps: $0.reps.filter { $0.type == "public.file-url" }) }.filter { !$0.reps.isEmpty }
    if !files.isEmpty {
        let names = files.flatMap(\.reps).map { rep in
            let raw = String(data: rep.data, encoding: .utf8) ?? ""
            return URL(string: raw)?.lastPathComponent ?? raw
        }
        return (.files, names.joined(separator: "\n"), files)
    }
    let reps = snapshot.items.flatMap(\.reps)
    if let string = reps.first(where: { $0.type == "public.utf8-plain-text" }) {
        guard let text = String(data: string.data, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let isURL = (trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://")) && trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
        return (isURL ? .url : .text, text, [SnapshotItem(reps: [string])])
    }
    if let link = reps.first(where: { $0.type == "public.url" }), let text = String(data: link.data, encoding: .utf8) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://")), trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        return (.url, text, [SnapshotItem(reps: [link])])
    }
    if let image = reps.first(where: { $0.type == "public.png" }) ?? reps.first(where: { $0.type == "public.tiff" }) {
        var text = "Изображение"
        if let source = CGImageSourceCreateWithData(image.data as CFData, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
           let height = properties[kCGImagePropertyPixelHeight] as? NSNumber {
            text += " \(width.intValue)×\(height.intValue)"
        }
        return (.image, text, [SnapshotItem(reps: [image])])
    }
    return nil
}

public func classify(_ snapshot: Snapshot) -> Classified? {
    let snapshot = storable(snapshot)
    guard let (kind, text, main) = primary(snapshot) else { return nil }
    var hasher = SHA256()
    hasher.update(data: Data(kind.rawValue.utf8))
    for item in main {
        for rep in item.reps {
            var size = UInt64(rep.data.count).bigEndian
            withUnsafeBytes(of: &size) { hasher.update(data: Data($0)) }
            hasher.update(data: rep.data)
        }
    }
    let hash = hasher.finalize().map { String(format: "%02x", $0) }.joined()
    return Classified(kind: kind, text: text, hash: hash, bytes: snapshot.items.flatMap(\.reps).reduce(0) { $0 + $1.data.count }, items: snapshot.items)
}

public func selectRepresentations(_ snapshot: Snapshot, maxBytes: Int) throws -> Snapshot {
    let clean = storable(snapshot)
    let bytes = clean.items.flatMap(\.reps).reduce(0) { $0 + $1.data.count }
    if bytes <= maxBytes { return clean }
    guard let (_, _, main) = primary(clean) else { throw SkipReason.tooLarge }
    guard main.flatMap(\.reps).reduce(0, { $0 + $1.data.count }) <= maxBytes else { throw SkipReason.tooLarge }
    return Snapshot(items: main, sourceBundleID: snapshot.sourceBundleID)
}

public func plainTextForPaste(kind: ClipKind, text: String, items: [[Representation]]) -> String {
    guard kind == .files else { return text }
    return items.flatMap { $0 }.filter { $0.type == "public.file-url" }.compactMap {
        guard let raw = String(data: $0.data, encoding: .utf8), let url = URL(string: raw), url.isFileURL else { return nil }
        return url.path
    }.joined(separator: "\n")
}

public func readSnapshot(types: [[String]], sourceBundleID: String?, maxBytes: Int, read: (Int, String) -> Data?) throws -> Snapshot {
    let available = types.map { Set($0).intersection(allowedPasteboardTypes) }
    var main: [(Int, String)] = []
    if available.contains(where: { $0.contains("public.file-url") }) {
        main = available.indices.filter { available[$0].contains("public.file-url") }.map { ($0, "public.file-url") }
    } else {
        for type in ["public.utf8-plain-text", "public.url", "public.png", "public.tiff"] {
            if let index = available.firstIndex(where: { $0.contains(type) }) { main = [(index, type)]; break }
        }
    }
    guard !main.isEmpty else { return Snapshot(items: [], sourceBundleID: sourceBundleID) }
    var items = [SnapshotItem](repeating: SnapshotItem(reps: []), count: types.count)
    var bytes = 0
    var visited = Set<String>()
    for (index, type) in main {
        visited.insert("\(index):\(type)")
        guard let data = read(index, type) else { continue }
        guard data.count <= maxBytes - bytes else { throw SkipReason.tooLarge }
        bytes += data.count
        items[index].reps.append(Representation(type: type, data: data))
    }
    guard bytes > 0 else { return Snapshot(items: [], sourceBundleID: sourceBundleID) }
    outer: for type in ["public.utf8-plain-text", "public.file-url", "public.png", "public.tiff", "public.rtf", "public.html", "public.url"] {
        for index in available.indices where available[index].contains(type) && !visited.contains("\(index):\(type)") {
            if bytes >= maxBytes { break outer }
            guard let data = read(index, type) else { continue }
            guard data.count <= maxBytes - bytes else { break outer }
            bytes += data.count
            items[index].reps.append(Representation(type: type, data: data))
        }
    }
    return Snapshot(items: items.filter { !$0.reps.isEmpty }, sourceBundleID: sourceBundleID)
}
