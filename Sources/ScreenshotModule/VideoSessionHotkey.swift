import Foundation
import HomyakCore

@MainActor package final class VideoSessionHotkey {
    private let id: String
    private let combo: KeyCombo
    private let hotkeys: HotkeyCenter
    private let notifications: NotificationCenter
    private var observer: NSObjectProtocol?
    private var assigning = false
    private var handler: (() -> Void)?

    package init(id: String, combo: KeyCombo, hotkeys: HotkeyCenter, notifications: NotificationCenter = .default) {
        self.id = id; self.combo = combo; self.hotkeys = hotkeys; self.notifications = notifications
        observer = notifications.addObserver(forName: .homyakHotkeyRecordingChanged, object: nil, queue: .main) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.assigning = notification.userInfo?["recording"] as? Bool ?? false
                if self.assigning { self.hotkeys.unregister(id: self.id) }
                else { self.register() }
            }
        }
    }

    package func activate(_ handler: @escaping () -> Void) {
        self.handler = handler
        register()
    }

    package func deactivate() {
        handler = nil
        hotkeys.unregister(id: id)
    }

    private func register() {
        guard !assigning, let handler else { return }
        hotkeys.register(id: id, combo: combo, handler: handler)
    }

    deinit { if let observer { notifications.removeObserver(observer) } }
}
