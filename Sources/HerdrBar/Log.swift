import Foundation

/// A small append-only log at ~/Library/Logs/HerdrBar.log, for checking what
/// the app did (notifications, stream reconnects) without a debugger.
enum Log {
    private static let queue = DispatchQueue(label: "herdrbar.log")
    private static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/HerdrBar.log")

    static func write(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        queue.async {
            guard let data = line.data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else {
                try? data.write(to: url)
            }
        }
    }
}
