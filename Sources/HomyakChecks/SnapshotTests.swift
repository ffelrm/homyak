import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import ClipboardModule

func textSnapshot(_ text: String, extras: [Representation] = []) -> Snapshot {
    Snapshot(items: [SnapshotItem(reps: [Representation(type: "public.utf8-plain-text", data: Data(text.utf8))] + extras)], sourceBundleID: nil)
}

func pngData() throws -> Data {
    let context = try require(CGContext(data: nil, width: 3, height: 2, bitsPerComponent: 8, bytesPerRow: 12, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let image = try require(context.makeImage())
    let data = NSMutableData()
    let destination = try require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    check(CGImageDestinationFinalize(destination))
    return data as Data
}

func sensitiveMarkers(marker: String) {
    check(skipReason(types: [marker, "public.utf8-plain-text"], sourceBundleID: nil, excluded: []) != nil)
}

func excludedAndOrdinary() {
    check(skipReason(types: [], sourceBundleID: "secret.app", excluded: ["secret.app"]) != nil)
    check(skipReason(types: ["public.utf8-plain-text"], sourceBundleID: "normal.app", excluded: ["secret.app"]) == nil)
}

func classification() throws {
    let plain = try require(classify(textSnapshot("Hello")))
    check(plain.kind == .text)
    check(plain.text == "Hello")
    check(plain.hash == classify(textSnapshot("Hello"))?.hash)
    check(plain.hash != classify(textSnapshot("Other"))?.hash)
    check(classify(textSnapshot("  https://example.org/a  "))?.kind == .url)
    check(classify(textSnapshot("https://example.org\nnext"))?.kind == .text)
    check(classify(textSnapshot("https://example.org/a b"))?.kind == .text)
    check(classify(textSnapshot(" \n\t ")) == nil)
    let files = Snapshot(items: [SnapshotItem(reps: [Representation(type: "public.file-url", data: Data("file:///tmp/one.txt".utf8))]), SnapshotItem(reps: [Representation(type: "public.file-url", data: Data("file:///tmp/two.txt".utf8))])], sourceBundleID: nil)
    check(classify(files)?.kind == .files)
    check(classify(files)?.text == "one.txt\ntwo.txt")
    let image = Snapshot(items: [SnapshotItem(reps: [Representation(type: "public.png", data: try pngData())])], sourceBundleID: nil)
    check(classify(image)?.kind == .image)
    check(classify(image)?.text == "Изображение 3×2")
    let fallback = Snapshot(items: [SnapshotItem(reps: [Representation(type: "public.png", data: Data([1]))])], sourceBundleID: nil)
    check(classify(fallback)?.text == "Изображение")
    check(classify(textSnapshot("caption", extras: image.items[0].reps))?.kind == .text)
    check(classify(textSnapshot("caption", extras: files.items[0].reps))?.kind == .files)
}

func representationSelection() throws {
    let snapshot = textSnapshot("small", extras: [Representation(type: "dyn.test", data: Data(repeating: 1, count: 100)), Representation(type: "local.pult.own", data: Data()), Representation(type: "public.rtf", data: Data(repeating: 2, count: 30))])
    let normal = try selectRepresentations(snapshot, maxBytes: 1000)
    check(normal.items[0].reps.map(\.type) == ["public.utf8-plain-text", "public.rtf"])
    check(classify(normal)?.bytes == 35)
    let reduced = try selectRepresentations(snapshot, maxBytes: 5)
    check(reduced.items[0].reps.map(\.type) == ["public.utf8-plain-text"])
    expectThrows( SkipReason.tooLarge) { _ = try selectRepresentations(snapshot, maxBytes: 4) }
}

func filePathsAndPrimaryLimit() throws {
    let snapshot = Snapshot(items: [SnapshotItem(reps: [Representation(type: "public.file-url", data: Data("file:///tmp/one%20two.txt".utf8)), Representation(type: "public.utf8-plain-text", data: Data(repeating: 1, count: 100))]), SnapshotItem(reps: [Representation(type: "public.file-url", data: Data("file:///tmp/three.txt".utf8))])], sourceBundleID: nil)
    let reduced = try selectRepresentations(snapshot, maxBytes: 60)
    check(reduced.items.count == 2)
    check(reduced.items.flatMap(\.reps).allSatisfy { $0.type == "public.file-url" })
    let clip = try require(classify(reduced))
    check(plainTextForPaste(kind: clip.kind, text: clip.text, items: reduced.items.map(\.reps)) == "/tmp/one two.txt\n/tmp/three.txt")
    expectThrows( SkipReason.tooLarge) { _ = try selectRepresentations(snapshot, maxBytes: 1) }
}
