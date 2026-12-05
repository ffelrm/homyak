import Foundation

public enum UpdateCommand: String, CaseIterable {
    case start, cancel, relaunch, check, install, stop, quit, ping
}

public enum UpdateState: String, CaseIterable {
    case hello, relaunching, cancelling, alive, started, checking, ready, installationRequested, upToDate, error, permissionRequired, installationFailed, cancellationFailed, stopped
}

public enum UpdateChannel {
    public static let commandName = Notification.Name("local.pult.updater.command")
    public static let stateName = Notification.Name("local.pult.updater.state")

    public static func encode(_ value: String, session: UUID) -> String {
        session.uuidString + ":" + value
    }

    public static func command(_ object: Any?, session: UUID) -> UpdateCommand? {
        decode(object, session: session).flatMap(UpdateCommand.init(rawValue:))
    }

    public static func state(_ object: Any?, session: UUID) -> UpdateState? {
        decode(object, session: session).flatMap(UpdateState.init(rawValue:))
    }

    public static func helloSession(_ object: Any?) -> UUID? {
        guard let value = object as? String, value.count == 42,
              let session = UUID(uuidString: String(value.prefix(36))),
              value == encode(UpdateState.hello.rawValue, session: session) else { return nil }
        return session
    }

    private static func decode(_ object: Any?, session: UUID) -> String? {
        guard let value = object as? String, value.hasPrefix(session.uuidString + ":") else { return nil }
        return String(value.dropFirst(37))
    }
}
