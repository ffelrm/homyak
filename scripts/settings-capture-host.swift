import AppKit
import CoreGraphics
import Foundation

enum CaptureError: Error, CustomStringConvertible {
    case failed(String)
    var description: String { switch self { case .failed(let message): return message } }
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count >= 5 else { fatalError("usage: settings-capture-host app frames stdout stderr renderer-arguments...") }
let appURL = URL(fileURLWithPath: arguments[0]).standardizedFileURL
let directory = URL(fileURLWithPath: arguments[1])
let requestURL = directory.appendingPathComponent("host-focus-request.json")
let completionURL = directory.appendingPathComponent("host-focus-complete.json")
let previousApplication = NSWorkspace.shared.frontmostApplication
let launcher = Process()
launcher.executableURL = URL(fileURLWithPath: "/usr/bin/open")
launcher.arguments = ["-n", "-W", "--env", "HOMYAK_SETTINGS_PREVIEW_HOST_CAPTURE=1", "--stdout", arguments[2], "--stderr", arguments[3], appURL.path, "--args"] + Array(arguments.dropFirst(4))

func waitForExit(_ process: Process, timeout: TimeInterval) throws {
    let deadline = Date().addingTimeInterval(timeout)
    while process.isRunning, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    guard !process.isRunning else { process.terminate(); throw CaptureError.failed("owned capture/launcher process timed out") }
    process.waitUntilExit()
}

func complete(_ success: Bool, error: String = "") throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: ["success": success, "error": error]).write(to: completionURL, options: .atomic)
}

do {
    try launcher.run()
    defer { previousApplication?.activate(options: []) }
    let deadline = Date().addingTimeInterval(30)
    while !FileManager.default.fileExists(atPath: requestURL.path), launcher.isRunning, Date() < deadline {
        Thread.sleep(forTimeInterval: 0.02)
    }
    guard FileManager.default.fileExists(atPath: requestURL.path) else { throw CaptureError.failed("fixture did not request host capture before exit/timeout") }
    guard let request = try JSONSerialization.jsonObject(with: Data(contentsOf: requestURL)) as? [String: Any],
          request["version"] as? Int == 1,
          let pid = request["pid"] as? Int32, pid > 0,
          let number = request["windowNumber"] as? UInt32, number > 0,
          let frame = request["frame"] as? [Double], frame.count == 4, frame.allSatisfy({ $0.isFinite }), frame[2] > 0, frame[3] > 0,
          let owner = NSRunningApplication(processIdentifier: pid), owner.bundleURL?.standardizedFileURL == appURL,
          let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, number) as? [[String: Any]], info.count == 1,
          let window = info.first, window[kCGWindowNumber as String] as? UInt32 == number,
          window[kCGWindowOwnerPID as String] as? Int32 == pid,
          window[kCGWindowIsOnscreen as String] as? Bool == true,
          let bounds = window[kCGWindowBounds as String] as? [String: Double],
          let mainScreen = NSScreen.screens.first,
          bounds["X"] == frame[0], bounds["Y"] == mainScreen.frame.maxY - (frame[1] + frame[3]),
          bounds["Width"] == frame[2], bounds["Height"] == frame[3] else {
        throw CaptureError.failed("host refused capture: fixture window identity/frame mismatch")
    }
    let capture = Process()
    capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    capture.arguments = ["-x", "-o", "-l", String(number), directory.appendingPathComponent("host-focus.png").path]
    let errors = Pipe()
    capture.standardError = errors
    try capture.run()
    try waitForExit(capture, timeout: 8)
    let message = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    guard capture.terminationStatus == 0 else { throw CaptureError.failed("host screencapture: " + message) }
    try complete(true)
    try waitForExit(launcher, timeout: 20)
    guard launcher.terminationStatus == 0 else { throw CaptureError.failed("preview launcher failed") }
} catch {
    try? complete(false, error: String(describing: error))
    fputs("Settings capture host failed: \(error)\n", stderr)
    if launcher.isRunning { launcher.terminate() }
    exit(1)
}
