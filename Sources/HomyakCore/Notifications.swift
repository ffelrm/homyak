import AppKit

public extension Notification.Name {
    static let homyakOpenSettings = Notification.Name("local.pult.openSettings")
    static let homyakScreenshotWillBegin = Notification.Name("local.pult.screenshotWillBegin")
    static let homyakScreenshotDidEnd = Notification.Name("local.pult.screenshotDidEnd")
}

public extension HomyakAppearance {
    @MainActor func apply() {
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}
