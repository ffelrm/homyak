import Foundation
import Combine
import Carbon.HIToolbox

public extension Notification.Name {
    static let homyakSettingsDidChange = Notification.Name("local.pult.settingsDidChange")
    static let homyakHotkeyRecordingChanged = Notification.Name("local.pult.hotkeyRecordingChanged")
}

public enum HomyakAppearance: String, CaseIterable, Sendable {
    case system, light, dark

    public var title: String {
        switch self {
        case .system: return "Системное"
        case .light: return "Светлое"
        case .dark: return "Тёмное"
        }
    }
}

public final class HomyakSettings: ObservableObject {
    public static let shared = HomyakSettings()
    public let objectWillChange = ObservableObjectPublisher()
    private let defaults: UserDefaults
    public let layoutVocabulary: LayoutVocabulary

    public init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        layoutVocabulary = LayoutVocabulary(defaults: defaults, now: now)
        defaults.register(defaults: [
            "clipboardEnabled": true,
            "pasteOnSingleClick": false,
            "screenshotsEnabled": true,
            "layoutEnabled": true,
            "retentionDays": 30,
            "maxItems": 2000,
            "maxClipMegabytes": 20,
            "maxHistoryMegabytes": 1024,
            "excludedBundleIDs": ["com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop", "org.keepassxc.keepassxc", "com.apple.keychainaccess", "com.apple.Passwords"],
            "layoutAutoSwitch": true,
            "layoutTypoFix": false,
            "layoutKeepQuotes": true,
            "layoutExcludedBundleIDs": ["com.apple.Terminal", "com.googlecode.iterm2", "com.jetbrains.PhpStorm", "com.microsoft.VSCode", "com.jetbrains.intellij.ce"],
            "recordingPaused": false,
            "appearance": "system",
            "screenshotDimLevel": 0.7
        ])
        layoutVocabulary.onChange = { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.objectWillChange.send()
                NotificationCenter.default.post(name: .homyakSettingsDidChange, object: self, userInfo: ["key": "layoutVocabulary"])
            }
        }
    }

    private func set(_ value: Any, key: String) {
        objectWillChange.send()
        defaults.set(value, forKey: key)
        NotificationCenter.default.post(name: .homyakSettingsDidChange, object: self, userInfo: ["key": key])
    }

    public var videoDirectoryBookmark: Data? {
        get { defaults.data(forKey: "videoDirectoryBookmark") }
        set {
            objectWillChange.send()
            defaults.set(newValue, forKey: "videoDirectoryBookmark")
            NotificationCenter.default.post(name: .homyakSettingsDidChange, object: self, userInfo: ["key": "videoDirectoryBookmark"])
        }
    }

    public var appearance: HomyakAppearance {
        get { HomyakAppearance(rawValue: defaults.string(forKey: "appearance") ?? "system") ?? .system }
        set { set(newValue.rawValue, key: "appearance") }
    }

    public var clipboardEnabled: Bool {
        get { defaults.bool(forKey: "clipboardEnabled") }
        set { set(newValue, key: "clipboardEnabled") }
    }

    public var pasteOnSingleClick: Bool {
        get { defaults.bool(forKey: "pasteOnSingleClick") }
        set { set(newValue, key: "pasteOnSingleClick") }
    }

    public var screenshotsEnabled: Bool {
        get { defaults.bool(forKey: "screenshotsEnabled") }
        set { set(newValue, key: "screenshotsEnabled") }
    }

    public var layoutEnabled: Bool {
        get { defaults.bool(forKey: "layoutEnabled") }
        set { set(newValue, key: "layoutEnabled") }
    }

    public var clipboardHotkey: KeyCombo {
        get {
            let standard = KeyCombo(keyCode: UInt32(kVK_ANSI_C), carbonModifiers: UInt32(shiftKey | cmdKey))
            let previousStandard = KeyCombo(keyCode: UInt32(kVK_ANSI_V), carbonModifiers: UInt32(controlKey | cmdKey))
            if let data = defaults.data(forKey: "clipboardHotkey"), let combo = try? JSONDecoder().decode(KeyCombo.self, from: data), combo != previousStandard { return combo }
            return standard
        }
        set {
            guard newValue != clipboardHotkey, hotkeyOwner(of: newValue, excluding: "clipboardHotkey") == nil, let data = try? JSONEncoder().encode(newValue) else { return }
            set(data, key: "clipboardHotkey")
        }
    }

    public func hotkeyOwner(of combo: KeyCombo, excluding key: String) -> String? {
        let owners: [(String, String, KeyCombo)] = [("clipboardHotkey", "Окно истории", clipboardHotkey), ("screenshotHotkey", "Снимок области", screenshotHotkey), ("videoHotkey", "Запись видео", videoHotkey), ("layoutCaseHotkey", "Смена регистра", layoutCaseHotkey)]
        return owners.first { $0.0 != key && $0.2 == combo }?.1
    }

    public static func boundedScreenshotDimLevel(_ value: Double) -> Double {
        value.isFinite ? min(0.9, max(0, value)) : 0.7
    }

    public var screenshotDimLevel: Double {
        get { Self.boundedScreenshotDimLevel(defaults.double(forKey: "screenshotDimLevel")) }
        set { set(Self.boundedScreenshotDimLevel(newValue), key: "screenshotDimLevel") }
    }

    public var screenshotHotkey: KeyCombo {
        get {
            if let data = defaults.data(forKey: "screenshotHotkey"), let combo = try? JSONDecoder().decode(KeyCombo.self, from: data) { return combo }
            return KeyCombo(keyCode: UInt32(kVK_ANSI_6), carbonModifiers: UInt32(shiftKey | cmdKey))
        }
        set {
            guard newValue != screenshotHotkey, hotkeyOwner(of: newValue, excluding: "screenshotHotkey") == nil, let data = try? JSONEncoder().encode(newValue) else { return }
            set(data, key: "screenshotHotkey")
        }
    }

    public var videoHotkey: KeyCombo {
        get {
            if let data = defaults.data(forKey: "videoHotkey"), let combo = try? JSONDecoder().decode(KeyCombo.self, from: data) { return combo }
            return KeyCombo(keyCode: UInt32(kVK_ANSI_7), carbonModifiers: UInt32(shiftKey | cmdKey))
        }
        set {
            guard newValue != videoHotkey, hotkeyOwner(of: newValue, excluding: "videoHotkey") == nil, let data = try? JSONEncoder().encode(newValue) else { return }
            set(data, key: "videoHotkey")
        }
    }

    public var layoutAutoSwitch: Bool {
        get { defaults.bool(forKey: "layoutAutoSwitch") }
        set { set(newValue, key: "layoutAutoSwitch") }
    }
    public var layoutTypoFix: Bool {
        get { defaults.bool(forKey: "layoutTypoFix") }
        set { set(newValue, key: "layoutTypoFix") }
    }
    public var layoutKeepQuotes: Bool {
        get { defaults.bool(forKey: "layoutKeepQuotes") }
        set { set(newValue, key: "layoutKeepQuotes") }
    }
    public var layoutExcludedBundleIDs: [String] {
        get { defaults.stringArray(forKey: "layoutExcludedBundleIDs") ?? [] }
        set { set(Array(Set(newValue)).sorted(), key: "layoutExcludedBundleIDs") }
    }
    public var layoutCaseHotkey: KeyCombo {
        get {
            if let data = defaults.data(forKey: "layoutCaseHotkey"), let combo = try? JSONDecoder().decode(KeyCombo.self, from: data) { return combo }
            return KeyCombo(keyCode: UInt32(kVK_ANSI_Z), carbonModifiers: UInt32(controlKey | optionKey))
        }
        set {
            guard newValue != layoutCaseHotkey, hotkeyOwner(of: newValue, excluding: "layoutCaseHotkey") == nil, let data = try? JSONEncoder().encode(newValue) else { return }
            set(data, key: "layoutCaseHotkey")
        }
    }

    public var retentionDays: Int {
        get { min(365, max(1, defaults.integer(forKey: "retentionDays"))) }
        set { set(min(365, max(1, newValue)), key: "retentionDays") }
    }

    public var maxItems: Int {
        get { min(10000, max(100, defaults.integer(forKey: "maxItems"))) }
        set { set(min(10000, max(100, newValue)), key: "maxItems") }
    }

    public var maxClipMegabytes: Int {
        get { min(1024, max(1, defaults.integer(forKey: "maxClipMegabytes"))) }
        set { set(min(1024, max(1, newValue)), key: "maxClipMegabytes") }
    }

    public var maxHistoryMegabytes: Int {
        get { min(102400, max(1, defaults.integer(forKey: "maxHistoryMegabytes"))) }
        set { set(min(102400, max(1, newValue)), key: "maxHistoryMegabytes") }
    }

    public var excludedBundleIDs: [String] {
        get { defaults.stringArray(forKey: "excludedBundleIDs") ?? [] }
        set { set(Array(Set(newValue)).sorted(), key: "excludedBundleIDs") }
    }

    public var recordingPaused: Bool {
        get { defaults.bool(forKey: "recordingPaused") }
        set { set(newValue, key: "recordingPaused") }
    }
}
