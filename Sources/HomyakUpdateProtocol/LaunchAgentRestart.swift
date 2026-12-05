import Foundation

public enum LaunchAgentRestart {
    public enum Result { case notRegistered, started, failed }
    public static func kickstart(host: URL, run: ([String]) -> (Int32, String)? = runLaunchctl) -> Result {
        let service = "gui/\(getuid())/local.pult.agent"
        guard let (status, output) = run(["print", service]) else { return .failed }
        guard status == 0 else { return .notRegistered }
        let executable = host.appendingPathComponent("Contents/MacOS/Pult").standardizedFileURL.path
        let matches = output.components(separatedBy: .newlines).contains {
            let line = $0.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("program = ") else { return false }
            return String(line.dropFirst(10)).trimmingCharacters(in: CharacterSet(charactersIn: "\"")) == executable
        }
        guard matches else { return .notRegistered }
        return run(["kickstart", service])?.0 == 0 ? .started : .failed
    }

    public static func runLaunchctl(_ arguments: [String]) -> (Int32, String)? {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        guard FileManager.default.createFile(atPath: output.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let handle = try? FileHandle(forWritingTo: output) else { return nil }
        defer { try? handle.close(); try? FileManager.default.removeItem(at: output) }
        let process = Process()
        let ended = DispatchSemaphore(value: 0)
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = handle
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in ended.signal() }
        do { try process.run() } catch { return nil }
        guard ended.wait(timeout: .now() + 5) == .success else {
            if process.isRunning { process.terminate() }
            return nil
        }
        return (process.terminationStatus, (try? String(contentsOf: output, encoding: .utf8)) ?? "")
    }
}

@MainActor public final class LaunchAgentRecovery {
    private var started = false
    private let kick: (@escaping (LaunchAgentRestart.Result) -> Void) -> Void
    private let wait: (TimeInterval, @escaping (Bool) -> Void) -> Void
    private let open: (@escaping (Bool) -> Void) -> Void

    public init(kick: @escaping (@escaping (LaunchAgentRestart.Result) -> Void) -> Void, wait: @escaping (TimeInterval, @escaping (Bool) -> Void) -> Void, open: @escaping (@escaping (Bool) -> Void) -> Void) {
        self.kick = kick
        self.wait = wait
        self.open = open
    }

    public func start(useAgent: Bool, completion: @escaping (Bool) -> Void) {
        guard !started else { return }
        started = true
        guard useAgent else { open(completion); return }
        kick { result in
            if result == .started {
                self.wait(10) { running in
                    if running { completion(true) }
                    else { self.open(completion) }
                }
            } else { self.open(completion) }
        }
    }
}
