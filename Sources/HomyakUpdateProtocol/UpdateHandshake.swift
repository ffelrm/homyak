import Foundation

public struct UpdateHelperHandshake {
    public let session: UUID
    public private(set) var mode: UpdateCommand?
    private let startedAt: TimeInterval
    private let now: () -> TimeInterval

    public init(session: UUID = UUID(), now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.session = session
        self.now = now
        startedAt = now()
    }

    public var expired: Bool { mode == nil && now() - startedAt >= 10 }

    public func cancelsRelaunch(_ command: UpdateCommand) -> Bool {
        mode == .relaunch && (command == .stop || command == .quit)
    }

    public mutating func receive(_ command: UpdateCommand) -> Bool {
        guard mode == nil, !expired, command == .start || command == .cancel || command == .relaunch else { return false }
        mode = command
        return true
    }
}
