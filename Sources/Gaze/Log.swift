import Foundation
import os

/// Writes to the unified log and to ~/Library/Logs/Gaze.log, so what happened behind the lock screen
/// can be read afterwards. Never pass the password or anything derived from it.
enum Log {
    private static let logger = Logger(subsystem: "io.github.abdulbaxit.gaze", category: "gaze")
    private static let queue = DispatchQueue(label: "gaze.log")
    private static let maxBytes = 1_000_000

    static let fileURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Gaze.log")

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    static func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
        let line = "\(stamp.string(from: Date())) \(message)\n"
        queue.async {
            let fm = FileManager.default
            if let size = (try? fm.attributesOfItem(atPath: fileURL.path))?[.size] as? Int, size > maxBytes {
                try? fm.removeItem(at: fileURL.appendingPathExtension("old"))
                try? fm.moveItem(at: fileURL, to: fileURL.appendingPathExtension("old"))
            }
            if !fm.fileExists(atPath: fileURL.path) {
                fm.createFile(atPath: fileURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            guard let handle = try? FileHandle(forWritingTo: fileURL) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        }
    }
}
