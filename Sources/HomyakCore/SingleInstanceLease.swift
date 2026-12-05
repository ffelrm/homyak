import Foundation
import Darwin

public final class SingleInstanceLease {
    private let descriptor: Int32
    private init(descriptor: Int32) { self.descriptor = descriptor }
    deinit { close(descriptor) }

    public static func acquire(at url: URL) throws -> SingleInstanceLease? {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let descriptor = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        if flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            close(descriptor)
            if code == EWOULDBLOCK { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        return SingleInstanceLease(descriptor: descriptor)
    }
}

public enum AppExitPolicy {
    public static let normal: Int32 = 0
    public static let installation: Int32 = 0
    public static func duplicate(acquired: Bool, activate: () -> Void) -> Int32? {
        guard !acquired else { return nil }
        activate()
        return normal
    }
}
