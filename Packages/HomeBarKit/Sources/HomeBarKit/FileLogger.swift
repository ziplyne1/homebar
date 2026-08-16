// Plain-text log file, since `print()` from a GUI-launched app doesn't show
// up in `log show`/`log stream` and Xcode's console isn't available once the
// app is running standalone (login item, `open`, etc).
import Foundation

public enum FileLogger {
    public static var logPath: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/HomeBar.log")
    }

    private static let lock = NSLock()

    public static func log(_ message: String) {
        lock.lock()
        defer { lock.unlock() }
        let line = "[\(ISO8601DateFormatter().string(from: Date()))] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: logPath) {
            defer { try? handle.close() }
            handle.seekToEndOfFile()
            handle.write(data)
        } else {
            try? FileManager.default.createDirectory(at: logPath.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: logPath)
        }
    }
}
