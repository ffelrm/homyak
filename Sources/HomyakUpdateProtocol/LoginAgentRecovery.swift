import Foundation

@MainActor public final class LoginAgentRecovery {
    public static let initialWaitTimeout: TimeInterval = 15
    public static let refreshWaitTimeout: TimeInterval = 10
    private var started = false
    private let wait: (TimeInterval, @escaping (Bool) -> Void) -> Void
    private let refresh: (@escaping (Int32) -> Void) -> Void
    private let open: (@escaping (Bool) -> Void) -> Void

    public init(wait: @escaping (TimeInterval, @escaping (Bool) -> Void) -> Void, refresh: @escaping (@escaping (Int32) -> Void) -> Void, open: @escaping (@escaping (Bool) -> Void) -> Void) {
        self.wait = wait
        self.refresh = refresh
        self.open = open
    }

    public func start(maintenanceExitCode: Int32, completion: @escaping (Bool) -> Void) {
        guard !started else { return }
        started = true
        guard maintenanceExitCode == 0 else { open(completion); return }
        wait(Self.initialWaitTimeout) { running in
            guard !running else { completion(true); return }
            self.refresh { code in
                guard code == 0 else { self.open(completion); return }
                self.wait(Self.refreshWaitTimeout) { running in
                    if running { completion(true) }
                    else { self.open(completion) }
                }
            }
        }
    }
}
