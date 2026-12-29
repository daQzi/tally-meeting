import Foundation

/// Existing sessions store one absolute file path. Older resumed sessions point only
/// to the last timestamped file. Resolve their siblings without migrating the database.
public enum RecordingSegments {
    public static func files(path: String, directory: URL) throws -> [URL] {
        guard !path.isEmpty else { return [] }
        let anchor = URL(fileURLWithPath: path).standardizedFileURL
        let stem = anchor.deletingPathExtension().lastPathComponent
        let id = String(stem.prefix(36))
        guard UUID(uuidString: id) != nil,
              anchor.deletingLastPathComponent().path == directory.standardizedFileURL.path,
              order(anchor, id: id) != nil else { return [anchor] }
        let candidates = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let sorted = candidates.compactMap { url -> (URL, UInt64)? in
            guard let stamp = order(url, id: id) else { return nil }
            return (url, stamp)
        }.sorted { $0.1 < $1.1 }
        return sorted.isEmpty ? [anchor] : sorted.map(\.0)
    }

    private static func order(_ file: URL, id: String) -> UInt64? {
        let stem = file.deletingPathExtension().lastPathComponent
        if stem == id, ["m4a", "mp3", "wav", "mp4", "flac", "aac", "ogg", "webm", "mov", "aiff", "caf"].contains(file.pathExtension.lowercased()) { return 0 }
        guard stem.hasPrefix(id + "-"), file.pathExtension == "m4a" else { return nil }
        let suffix = stem.dropFirst(id.count + 1)
        guard let stamp = UInt64(suffix) else { return nil }
        // Legacy filenames use Unix seconds, new ones use microseconds.
        return suffix.count <= 10 ? stamp * 1_000_000 : stamp
    }

    public static func remove(path: String, sessionID: String, directory: URL) throws {
        let urls = try files(path: path, directory: directory)
        let fm = FileManager.default
        for url in urls {
            guard UUID(uuidString: sessionID) != nil,
                  url.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path,
                  order(url, id: sessionID) != nil else { throw CocoaError(.fileWriteNoPermission) }
            do {
                guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                    throw CocoaError(.fileWriteNoPermission)
                }
                try fm.removeItem(at: url)
            } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                continue
            }
        }
    }

    public static func position(seconds: TimeInterval, durations: [TimeInterval]) -> (index: Int, time: TimeInterval)? {
        var remaining = max(0, seconds)
        for (index, duration) in durations.enumerated() {
            if remaining < duration || index == durations.count - 1 { return (index, min(duration, remaining)) }
            remaining -= duration
        }
        return nil
    }
}
