import Foundation
import ServiceManagement
import CryptoKit

@MainActor public protocol LoginLaunchService: AnyObject {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
    func unregisterForRefresh(_ completion: @escaping (Error?) -> Void)
}

public extension LoginLaunchService {
    func unregisterForRefresh(_ completion: @escaping (Error?) -> Void) {
        do { try unregister(); completion(nil) } catch { completion(error) }
    }
}

extension SMAppService: LoginLaunchService {
    public func unregisterForRefresh(_ completion: @escaping (Error?) -> Void) {
        unregister { error in Task { @MainActor in completion(error) } }
    }
}

@MainActor public final class LoginLaunchController {
    public static let shared = LoginLaunchController()
    public static let statusDidChange = Notification.Name("local.pult.loginLaunchChanged")
    public static let choiceKey = "loginLaunchExplicitChoice"
    public static let revisionKey = "loginLaunchRegisteredRevision"
    private static let deferredKey = "loginLaunchDeferredChoice"
    private static let pendingKey = "loginLaunchPendingChoice"
    private let defaults: UserDefaults
    private let agent: LoginLaunchService
    private let legacy: LoginLaunchService
    private let now: () -> Date
    private var bootstrapped = false
    private static let awaitingKey = "loginLaunchAwaitingManagedProcess"
    private let revision: String
    private var failure: Bool {
        get { defaults.bool(forKey: "loginLaunchRegistrationFailed") }
        set { defaults.set(newValue, forKey: "loginLaunchRegistrationFailed") }
    }
    public var prepareForChange: ((@escaping (Bool) -> Void) -> Void)?
    public var afterChange: (() -> Void)?
    public var cancelChange: (() -> Void)?
    public var canHandoff: () -> Bool = { true }
    private var pendingChange: Bool?
    private var changing = false
    private let isManagedProcess: Bool
    public var isAgentEnabled: Bool { agent.status == .enabled }
    public var isEnabled: Bool { agent.status == .enabled || agent.status == .requiresApproval }
    public var statusText: String {
        if pendingChange != nil { return "Закройте окна Хомяка и завершите снимок для изменения запуска." }
        if changing { return "Сохраняем историю перед перезапуском Хомяка…" }
        if failure { return "Не удалось изменить запуск. Разрешите Хомяка в Настройках системы → Основные → Объекты входа." }
        switch agent.status {
        case .requiresApproval: return "Разрешите Хомяка в Настройках системы → Основные → Объекты входа."
        case .notFound: return "Агент запуска недоступен. Переустановите Хомяка командой из README."
        case .notRegistered: return "Запуск при входе и восстановление после падения выключены."
        case .enabled: return "Запуск при входе и восстановление после падения включены."
        @unknown default: return "Проверьте Хомяка в Настройках системы → Основные → Объекты входа."
        }
    }

    public static func registrationRevision(version: String, plist: Data) -> String {
        version + ":" + SHA256.hash(data: plist).map { String(format: "%02x", $0) }.joined()
    }

    public init(defaults: UserDefaults = .standard, agent: LoginLaunchService = SMAppService.agent(plistName: "local.pult.agent.plist"), legacy: LoginLaunchService = SMAppService.mainApp, isManagedProcess: Bool = ProcessInfo.processInfo.environment["PULT_LAUNCH_AGENT"] == "1", revision: String? = nil, now: @escaping () -> Date = Date.init) {
        self.now = now
        self.defaults = defaults
        self.agent = agent
        self.legacy = legacy
        self.isManagedProcess = isManagedProcess
        self.revision = revision ?? Self.registrationRevision(version: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "", plist: (try? Data(contentsOf: Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LaunchAgents/local.pult.agent.plist"))) ?? Data())
    }

    public func bootstrap(installed: Bool = false, completion: @escaping () -> Void = {}) {
        guard !bootstrapped else { completion(); return }
        bootstrapped = true
        if let started = defaults.object(forKey: Self.awaitingKey) as? Date {
            if now().timeIntervalSince(started) >= 60 || now() < started { defaults.removeObject(forKey: Self.awaitingKey) }
        } else { defaults.removeObject(forKey: Self.awaitingKey) }
        if installed || isManagedProcess { defaults.removeObject(forKey: Self.awaitingKey) }
        let wantsEnabled = defaults.object(forKey: Self.choiceKey) as? Bool ?? true
        if wantsEnabled && agent.status != .enabled {
            if prepareForChange != nil && (legacy.status == .enabled || legacy.status == .requiresApproval) {
                if defaults.object(forKey: Self.awaitingKey) == nil { change(true, completion: completion) }
                else { failure = true; completion() }
                return
            }
            apply(true) {
                if !self.failure && self.agent.status == .enabled {
                    self.clearDeferredChoice(true)
                    self.clearPendingChoice(true)
                    if !self.isManagedProcess && self.prepareForChange != nil && self.defaults.object(forKey: Self.awaitingKey) == nil {
                        self.change(true, completion: completion)
                        return
                    }
                }
                completion()
            }
            return
        }
        if isManagedProcess && agent.status == .enabled { failure = false }
        if defaults.object(forKey: Self.awaitingKey) != nil { failure = true; completion(); return }
        if installed && wantsEnabled {
            change(true, completion: completion)
            return
        }
        if defaults.object(forKey: Self.deferredKey) != nil {
            change(wantsEnabled, completion: completion)
            return
        }
        if defaults.bool(forKey: "loginLaunchAgentMigrated") {
            if defaults.object(forKey: Self.choiceKey) as? Bool != false && agent.status == .enabled && (defaults.string(forKey: Self.revisionKey) != revision || (!isManagedProcess && prepareForChange != nil)) {
                change(true, completion: completion)
            } else { completion() }
            return
        }
        change(defaults.object(forKey: Self.choiceKey) as? Bool ?? true, completion: completion)
    }

    public func setEnabled(_ enabled: Bool) {
        guard !changing else { return }
        defaults.set(enabled, forKey: Self.choiceKey)
        defaults.set(enabled, forKey: Self.deferredKey)
        change(enabled)
    }

    public func retryPendingChange() {
        guard let enabled = pendingChange, !changing, canHandoff() else { return }
        change(enabled)
    }

    private func change(_ enabled: Bool, completion: @escaping () -> Void = {}) {
        guard !changing else { return }
        defer { notify() }
        if let prepareForChange {
            guard canHandoff() else { pendingChange = enabled; completion(); return }
            pendingChange = nil
            changing = true
            prepareForChange { [weak self] ready in
                guard let self else { return }
                self.changing = false
                defer { self.notify() }
                guard ready else { self.failure = true; completion(); return }
                guard self.canHandoff() else { self.cancelChange?(); self.pendingChange = enabled; completion(); return }
                self.defaults.set(enabled, forKey: Self.pendingKey)
                self.defaults.set(self.now(), forKey: Self.awaitingKey)
                self.defaults.synchronize()
                self.afterChange?()
            }
        } else {
            apply(enabled) {
                if !self.failure { self.clearDeferredChoice(enabled) }
                completion()
            }
        }
    }

    public func performPendingChange(completion: @escaping (Bool) -> Void) {
        guard !isManagedProcess, let pending = defaults.object(forKey: Self.pendingKey) as? Bool else { completion(false); return }
        let enabled = defaults.object(forKey: Self.choiceKey) as? Bool ?? pending
        defaults.set(now(), forKey: Self.awaitingKey)
        defaults.synchronize()
        apply(enabled, forceRefresh: true) {
            if !self.failure {
                if enabled && self.agent.status == .enabled { self.clearPendingChoice(enabled) }
                self.clearDeferredChoice(enabled)
                if !enabled { self.defaults.removeObject(forKey: "loginLaunchAwaitingManagedProcess") }
            }
            self.defaults.synchronize()
            completion(!self.failure)
        }
    }

    public func refreshAgentRegistration(completion: @escaping (Bool) -> Void) {
        guard !isManagedProcess, defaults.object(forKey: Self.choiceKey) as? Bool != false else { completion(false); return }
        defaults.set(now(), forKey: Self.awaitingKey)
        defaults.synchronize()
        apply(true, forceRefresh: true) {
            self.defaults.synchronize()
            completion(!self.failure)
        }
    }

    private func clearPendingChoice(_ enabled: Bool) {
        if defaults.object(forKey: Self.pendingKey) as? Bool == enabled { defaults.removeObject(forKey: Self.pendingKey) }
    }

    private func clearDeferredChoice(_ enabled: Bool) {
        if defaults.object(forKey: Self.deferredKey) as? Bool == enabled { defaults.removeObject(forKey: Self.deferredKey) }
    }

    private func notify() { NotificationCenter.default.post(name: Self.statusDidChange, object: self) }

    private func apply(_ enabled: Bool, forceRefresh: Bool = false, completion: @escaping () -> Void) {
        failure = false
        do {
            if legacy.status == .enabled || legacy.status == .requiresApproval { try legacy.unregister() }
            guard legacy.status != .enabled && legacy.status != .requiresApproval else { failure = true; completion(); return }
        } catch { failure = true; completion(); return }
        let refresh = enabled && agent.status == .enabled && (forceRefresh || defaults.string(forKey: Self.revisionKey) != revision)
        let finish = {
            self.defaults.set(true, forKey: "loginLaunchAgentMigrated")
            self.notify()
            completion()
        }
        let register = {
            guard self.defaults.object(forKey: Self.choiceKey) as? Bool != false else { finish(); return }
            let previous = self.defaults.string(forKey: Self.revisionKey)
            let deferred = self.defaults.object(forKey: Self.deferredKey)
            self.clearDeferredChoice(enabled)
            self.defaults.set(self.revision, forKey: Self.revisionKey)
            self.defaults.set(true, forKey: "loginLaunchAgentMigrated")
            self.defaults.synchronize()
            do { try self.agent.register(); self.failure = false }
            catch {
                self.defaults.set(previous, forKey: Self.revisionKey)
                if self.defaults.object(forKey: Self.deferredKey) == nil { self.defaults.set(deferred, forKey: Self.deferredKey) }
                self.failure = true
            }
            finish()
        }
        if refresh || (!enabled && isEnabled) {
            guard !isManagedProcess else { failure = true; completion(); return }
            agent.unregisterForRefresh { error in
                guard error == nil else { self.failure = true; completion(); return }
                if enabled { register() }
                else { self.defaults.removeObject(forKey: Self.revisionKey); finish() }
            }
        } else if enabled && agent.status != .enabled { register() }
        else { finish() }
    }
}
