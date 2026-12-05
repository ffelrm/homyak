import AppKit
import HomyakCore

public protocol LayoutPasteboard: AnyObject {
    var count: Int { get }
    func selection() -> [[String: Data]]?
    func writeText(_ text: String) -> Bool
}

public final class SystemLayoutPasteboard: LayoutPasteboard {
    private let board = NSPasteboard.general
    public init() {}
    public var count: Int { board.changeCount }
    public func selection() -> [[String: Data]]? {
        guard let items = board.pasteboardItems, items.count == 1, let item = items.first else { return nil }
        let types = Set((board.types ?? []).map(\.rawValue) + item.types.map(\.rawValue))
        guard Set(sensitivePasteboardTypes).isDisjoint(with: types),
              let data = item.data(forType: .string), data.count <= 1024 * 1024 else { return nil }
        var result = [NSPasteboard.PasteboardType.string.rawValue: data]
        if types.contains("vscode-editor-data") {
            guard let metadata = item.data(forType: NSPasteboard.PasteboardType("vscode-editor-data")), metadata.count <= 65536 else { return nil }
            result["vscode-editor-data"] = metadata
        }
        return [result]
    }
    public func writeText(_ text: String) -> Bool {
        let item = NSPasteboardItem()
        guard item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType")),
              item.setString(text, forType: .string) else { return false }
        board.clearContents()
        return board.writeObjects([item])
    }
}

public final class LayoutSelection {
    public typealias Reader = (@escaping () -> [[String: Data]]?, @escaping ([[String: Data]]?) -> Void) -> Void
    private static let readQueue = DispatchQueue(label: "Homyak layout clipboard", qos: .userInitiated)
    private static let readLock = NSLock()
    private static var reading = false
    private let board: LayoutPasteboard
    private let historyHook: ClipboardHistoryHook
    private let quiet: QuietPasteboard
    private let later: (Double, @escaping () -> Void) -> Void
    private let now: () -> TimeInterval
    private let read: Reader
    private let report: (LayoutLogEvent) -> Void
    private let synchronize: (() -> Void) -> Void
    private var finished = false
    public init(board: LayoutPasteboard, quiet: QuietPasteboard = .shared, historyHook: ClipboardHistoryHook = .shared, later: @escaping (Double, @escaping () -> Void) -> Void = { delay, body in DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: body) }, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, read: Reader? = nil, report: @escaping (LayoutLogEvent) -> Void = LayoutDiagnostics.emit, synchronize: @escaping (() -> Void) -> Void = { $0() }) {
        self.report = report
        self.synchronize = synchronize
        self.historyHook = historyHook
        self.board = board; self.quiet = quiet; self.later = later; self.now = now
        self.read = read ?? { work, done in
            Self.readLock.lock()
            guard !Self.reading else { Self.readLock.unlock(); done(nil); return }
            Self.reading = true
            Self.readLock.unlock()
            Self.readQueue.async {
                let result = work()
                Self.readLock.lock(); Self.reading = false; Self.readLock.unlock()
                DispatchQueue.main.async { done(result) }
            }
        }
    }
    public static func selectedText(_ items: [[String: Data]]) -> String? {
        guard items.count == 1, let item = items.first, Set(sensitivePasteboardTypes).isDisjoint(with: item.keys),
              let data = item[NSPasteboard.PasteboardType.string.rawValue], data.count <= 1024 * 1024,
              let text = String(data: data, encoding: .utf8), !text.isEmpty,
              text.last?.unicodeScalars.allSatisfy({ !CharacterSet.newlines.contains($0) }) == true else { return nil }
        if let metadata = item["vscode-editor-data"] {
            guard let object = try? JSONSerialization.jsonObject(with: metadata) as? [String: Any],
                  object["isFromEmptySelection"] as? Bool == false else { return nil }
        }
        return text
    }
    public func run(valid: @escaping () -> Bool, send: @escaping (UInt16) -> Bool, transform: @escaping (String) -> String, pasted: @escaping () -> Void, completion: @escaping () -> Void) {
        guard valid() else { report(.selectionContext); completion(); return }
        let initial = board.count
        historyHook.captureCurrent { [self] in
            continueRun(initial: initial, valid: valid, send: send, transform: transform, pasted: pasted, completion: completion)
        }
    }
    private func continueRun(initial: Int, valid: @escaping () -> Bool, send: @escaping (UInt16) -> Bool, transform: @escaping (String) -> String, pasted: @escaping () -> Void, completion: @escaping () -> Void) {
        guard valid() else { report(.selectionContext); completion(); return }
        guard board.count == initial else { report(.selectionClipboard); completion(); return }
        guard quiet.begin() else { report(.selectionUnavailable); completion(); return }
        let deadline = now() + 0.25
        let finish: (LayoutLogEvent) -> Void = { [self] reason in
            guard !finished else { return }
            finished = true
            report(reason)
            if reason == .noChange { report(.empty) }
            quiet.end()
            completion()
        }
        guard send(8) else { finish(.selectionSend); return }
        later(0.25) { [self] in
            guard !finished else { return }
            finish(!valid() ? .selectionContext : board.count == initial ? .noChange : .selectionTimeout)
        }
        poll(initial: initial, deadline: deadline, valid: valid, send: send, transform: transform, pasted: pasted, finish: finish)
    }
    private func poll(initial: Int, deadline: TimeInterval, valid: @escaping () -> Bool, send: @escaping (UInt16) -> Bool, transform: @escaping (String) -> String, pasted: @escaping () -> Void, finish: @escaping (LayoutLogEvent) -> Void) {
        later(min(0.01, max(0, deadline - now()))) { [self] in
            guard !finished else { return }
            guard valid() else { finish(.selectionContext); return }
            guard now() < deadline else { finish(board.count == initial ? .noChange : .selectionTimeout); return }
            let copied = board.count
            if copied == initial {
                poll(initial: initial, deadline: deadline, valid: valid, send: send, transform: transform, pasted: pasted, finish: finish)
                return
            }
            guard copied == initial + 1 else { finish(.selectionClipboard); return }
            quiet.record(copied)
            read({ [board] in board.selection() }) { [self] items in
                guard !finished else { return }
                guard valid() else { finish(.selectionContext); return }
                guard now() < deadline else { finish(.selectionTimeout); return }
                guard board.count == copied else { finish(.selectionClipboard); return }
                guard let items, let text = Self.selectedText(items) else { finish(.selectionText); return }
                let converted = transform(text)
                synchronize {
                    guard valid() else { finish(.selectionContext); return }
                    guard board.count == copied else { finish(.selectionClipboard); return }
                    let success = board.writeText(converted)
                    let written = board.count
                    quiet.record(written)
                    guard success else { finish(.selectionWrite); return }
                    guard valid() else { finish(.selectionContext); return }
                    guard board.count == written else { finish(.selectionClipboard); return }
                    guard send(9) else { finish(.selectionSend); return }
                    pasted()
                    finish(.converted)
                }
            }
        }
    }
}
