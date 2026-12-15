import Foundation

/// A short, local record of how the app decided what is playing, written only when that
/// decision changes. It exists because a detection failure that heals itself leaves nothing
/// behind to examine: by the time anyone looks, the state is fine again.
///
/// Only bundle identifiers and statuses are written — never a track title or an artist.
/// Local build only; the App Store flavour keeps no such file.
enum DetectionLog {
    #if !APP_STORE
    static let fileURL: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Eqlume", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("detection.log")
    }()

    private static let queue = DispatchQueue(label: "com.gokturkgocen.Eqlume.detectionlog", qos: .utility)
    nonisolated(unsafe) private static var last = ""
    private static let maxBytes = 200_000

    /// Appends `line` with a timestamp, unless it repeats the previous line.
    static func note(_ line: String) {
        queue.async {
            guard line != last else { return }
            last = line
            let stamp = ISO8601DateFormatter().string(from: Date())
            guard let data = "\(stamp) \(line)\n".data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: fileURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
                if let size = try? handle.offset(), size > UInt64(maxBytes) { trim() }
            } else {
                try? data.write(to: fileURL)
            }
        }
    }

    /// Keeps the newest half, cut at a line boundary.
    private static func trim() {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return }
        let tail = text.suffix(maxBytes / 2)
        let kept = tail.drop(while: { $0 != "\n" }).dropFirst()
        try? String(kept).write(to: fileURL, atomically: true, encoding: .utf8)
    }
    #else
    static func note(_ line: String) {}
    #endif
}
