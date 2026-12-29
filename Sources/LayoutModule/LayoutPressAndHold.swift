import CoreGraphics
import Foundation

public struct LayoutPressAndHold {
    public static let delays: [TimeInterval] = [0.025, 0.06, 0.12]
    public static let decisionLimit: TimeInterval = 0.01
    private var last = 0
    public init() {}
    @discardableResult public mutating func keyDown() -> Int {
        last &+= 1
        return last
    }
    public var key: Int { last }
    public func isLast(_ key: Int) -> Bool { key == last }
    public static func apply(wordClosed: Bool, update: ((inout LayoutTypingState) -> Void) -> Void, cancel: () -> Void) {
        if wordClosed { update { $0.distrustClosedWord() } }
        cancel()
        if !wordClosed { update { $0.distrustWord() } }
    }
    public mutating func reported() { last &+= 1 }
    public static func visible(_ windows: [[String: Any]] = onScreen()) -> Bool {
        windows.contains { window in
            guard let owner = window[kCGWindowOwnerName as String] as? String else { return false }
            return owner.contains("PressAndHold") || owner == "PAH_Extension"
        }
    }
    public static func visible(within limit: TimeInterval, on queue: DispatchQueue, check: @escaping () -> Bool = { visible() }) -> Bool {
        final class Answer { var visible = false }
        let answer = Answer()
        let done = DispatchSemaphore(value: 0)
        queue.async {
            answer.visible = check()
            done.signal()
        }
        return done.wait(timeout: .now() + limit) == .success && answer.visible
    }
    public static func onScreen() -> [[String: Any]] {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    }
}
