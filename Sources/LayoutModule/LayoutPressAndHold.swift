import CoreGraphics
import Foundation

public struct LayoutPressAndHold {
    public static let delays: [TimeInterval] = [0.025, 0.06, 0.12]
    private var last = 0
    public init() {}
    @discardableResult public mutating func keyDown() -> Int {
        last &+= 1
        return last
    }
    public var key: Int { last }
    public func isLast(_ key: Int) -> Bool { key == last }
    public mutating func reported() { last &+= 1 }
    public static func visible(_ windows: [[String: Any]] = onScreen()) -> Bool {
        windows.contains { window in
            guard let owner = window[kCGWindowOwnerName as String] as? String else { return false }
            return owner.contains("PressAndHold") || owner == "PAH_Extension"
        }
    }
    public static func onScreen() -> [[String: Any]] {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    }
}
