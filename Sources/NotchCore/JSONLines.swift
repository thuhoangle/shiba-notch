import Darwin
import Foundation

/// Line access to append-only JSONL logs without holding a whole file in memory.
enum JSONLines {
    static let chunkSize = 1 << 20

    /// Calls `body` with each newline-terminated line after `offset` and returns the offset just
    /// past the last newline. A last line still being written has no newline yet, so it is left
    /// for the next call instead of being read half-done. Lines holding none of `needles` are
    /// skipped before they are copied.
    static func read(
        _ url: URL,
        from offset: UInt64,
        containing needles: [String],
        _ body: (Data) -> Void
    ) throws -> UInt64 {
        let needles = needles.map { Array($0.utf8) }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: offset)
        var consumed = offset
        var pending = Data()
        // Bytes of `pending` already searched, so a line spanning many chunks is scanned once.
        var searched = 0
        while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
            pending.append(chunk)
            let lineStart = splitLines(pending, searchFrom: searched, needles: needles, body)
            consumed += UInt64(lineStart)
            pending = pending.subdata(in: lineStart..<pending.count)
            searched = pending.count
        }
        return consumed
    }

    /// Hands each complete line of `buffer` to `body`; returns where the unfinished tail starts.
    private static func splitLines(
        _ buffer: Data,
        searchFrom: Int,
        needles: [[UInt8]],
        _ body: (Data) -> Void
    ) -> Int {
        buffer.withUnsafeBytes { raw -> Int in
            guard let base = raw.baseAddress else { return 0 }
            var lineStart = 0
            var cursor = searchFrom
            while cursor < raw.count, let hit = memchr(base + cursor, 0x0A, raw.count - cursor) {
                let newline = base.distance(to: UnsafeRawPointer(hit))
                let length = newline - lineStart
                let line = base + lineStart
                if length > 0,
                    needles.contains(where: { memmem(line, length, $0, $0.count) != nil })
                {
                    body(Data(bytes: line, count: length))
                }
                lineStart = newline + 1
                cursor = lineStart
            }
            return lineStart
        }
    }

    /// The complete lines in the last `maxBytes` of the file, newest first.
    static func tail(_ url: URL, maxBytes: Int) throws -> [Data] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        let start = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        try handle.seek(toOffset: start)
        let data = try handle.readToEnd() ?? Data()
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
        // Reading from mid-file cuts the first line; a file not ending in a newline is mid-write.
        if start > 0, !lines.isEmpty { lines.removeFirst() }
        if data.last != 0x0A, !lines.isEmpty { lines.removeLast() }
        return lines.reversed().map { Data($0) }
    }

    /// Cheap pre-filter so only lines that can matter are handed to JSONDecoder.
    static func contains(_ line: Data, _ needle: String) -> Bool {
        line.range(of: Data(needle.utf8)) != nil
    }

    static func date(_ text: String) -> Date? {
        let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        if let date = try? fractional.parse(text) { return date }
        return try? Date.ISO8601FormatStyle().parse(text)
    }
}

/// Modification date and size of a file, read without opening it.
struct FileStamp: Equatable {
    let modified: Date
    let size: UInt64

    init?(_ url: URL) {
        let keys: Set<URLResourceKey> = [
            .contentModificationDateKey, .fileSizeKey, .isRegularFileKey,
        ]
        guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
            let modified = values.contentModificationDate, let size = values.fileSize
        else { return nil }
        self.modified = modified
        self.size = UInt64(size)
    }
}
