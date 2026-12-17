import Foundation

/// Remembers how far each log file has been read so a refresh only parses appended lines.
struct TailedFiles {
    private(set) var offsets: [String: UInt64] = [:]
    /// The last read failure per file path; cleared once the file reads again.
    private(set) var errors: [String: String] = [:]

    /// Reads lines holding any of `needles` appended to `files` since the last call. A file
    /// now shorter than its offset was rewritten, so it is read again from the start after
    /// `onReset`. Files no longer in `files` are forgotten through `onReset` too.
    mutating func readAppended(
        containing needles: [String],
        _ files: [URL],
        onReset: (String) -> Void,
        line: (String, Data) -> Void
    ) {
        let paths = Set(files.map(\.path))
        for path in offsets.keys where !paths.contains(path) {
            offsets.removeValue(forKey: path)
            onReset(path)
        }
        errors = errors.filter { paths.contains($0.key) }
        for file in files {
            readAppended(file, containing: needles, onReset: onReset, line: line)
        }
    }

    private mutating func readAppended(
        _ file: URL,
        containing needles: [String],
        onReset: (String) -> Void,
        line: (String, Data) -> Void
    ) {
        let path = file.path
        var offset = offsets[path] ?? 0
        if let stamp = FileStamp(file), stamp.size < offset {
            onReset(path)
            offset = 0
        }
        do {
            offsets[path] = try JSONLines.read(file, from: offset, containing: needles) {
                line(path, $0)
            }
            errors.removeValue(forKey: path)
        } catch {
            errors[path] = "read \(path) from byte \(offset): \(error.localizedDescription)"
        }
    }
}

enum LogDirectory {
    /// Regular files in `directory` with `suffix`, modified at or after `since`.
    static func files(in directory: URL, suffix: String, modifiedSince since: Date) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasSuffix(suffix) }
            .map { directory.appendingPathComponent($0) }
            .filter { (FileStamp($0)?.modified ?? .distantPast) >= since }
    }
}
