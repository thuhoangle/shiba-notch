import Foundation

/// Token counts from one API response in a Claude Code transcript.
public struct TokenEntry: Codable, Sendable, Equatable {
    /// `message.id` + `requestId`: Claude Code writes one response as several lines that repeat
    /// the same usage, so totals must count each key once.
    public let key: String
    public let date: Date
    public let model: String
    public let input: Int
    public let output: Int
    public let cacheWrite: Int
    /// The part of `cacheWrite` that went to the 1-hour cache, which costs more than 5 minutes.
    public let cacheWrite1h: Int
    public let cacheRead: Int

    public var total: Int { input + output + cacheWrite + cacheRead }

    public init(
        key: String, date: Date, model: String,
        input: Int, output: Int, cacheWrite: Int, cacheWrite1h: Int = 0, cacheRead: Int
    ) {
        self.key = key
        self.date = date
        self.model = model
        self.input = input
        self.output = output
        self.cacheWrite = cacheWrite
        self.cacheWrite1h = cacheWrite1h
        self.cacheRead = cacheRead
    }
}

public enum LimitWindow: String, Codable, Sendable {
    case fiveHour = "five_hour"
    case sevenDay = "seven_day"
}

/// A request the plan rejected, with the server's own reset time.
public struct LimitHit: Codable, Sendable, Equatable {
    public let date: Date
    public let window: LimitWindow
    public let resetsAt: Date

    public init(date: Date, window: LimitWindow, resetsAt: Date) {
        self.date = date
        self.window = window
        self.resetsAt = resetsAt
    }
}

public enum UsageLine: Equatable, Sendable {
    case tokens(TokenEntry)
    case limit(LimitHit)

    private static let assistantMarker = Data(#""type":"assistant""#.utf8)

    /// Reads one transcript line. Only usage numbers, model, ids and times are decoded; message
    /// content is never kept. Returns nil for every other line type and for malformed JSON.
    public static func parse(_ line: Data) -> UsageLine? {
        // Most bytes are request blobs and tool output; skip them before paying for JSON.
        guard line.range(of: assistantMarker) != nil,
              let raw = try? decoder.decode(RawLine.self, from: line),
              raw.type == "assistant",
              let date = raw.timestamp.flatMap(parseDate)
        else { return nil }
        if let quota = raw.quotaLimits, let window = quota.rateLimitType.flatMap(LimitWindow.init),
           let resetsAt = quota.resetsAt {
            return .limit(LimitHit(
                date: date, window: window, resetsAt: Date(timeIntervalSince1970: resetsAt)))
        }
        guard let message = raw.message, let usage = message.usage, let model = message.model,
              model != "<synthetic>"
        else { return nil }
        let key = "\(message.id ?? "")|\(raw.requestId ?? "")"
        return .tokens(TokenEntry(
            key: key, date: date, model: model,
            input: usage.inputTokens ?? 0, output: usage.outputTokens ?? 0,
            cacheWrite: usage.cacheCreationInputTokens ?? 0,
            cacheWrite1h: usage.cacheCreation?.ephemeral1HInputTokens ?? 0,
            cacheRead: usage.cacheReadInputTokens ?? 0))
    }

    /// Parses every assistant line in `buffer`, which must hold whole lines. Searching the whole
    /// buffer for the marker, rather than splitting it into lines first, keeps the cost on the
    /// few lines that matter: the rest of a transcript is gigabytes of request blobs.
    public static func scan(_ buffer: Data, _ body: (UsageLine) -> Void) {
        var lines: [Range<Int>] = []
        buffer.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            assistantMarker.withUnsafeBytes { marker in
                guard let needle = marker.baseAddress else { return }
                var from = 0
                while from < raw.count,
                      let hit = memmem(base + from, raw.count - from, needle, marker.count) {
                    let at = base.distance(to: hit)
                    let start = lineStart(base, before: at)
                    let end = memchr(hit, 0x0A, raw.count - at).map { base.distance(to: $0) }
                        ?? raw.count
                    lines.append(start..<end)
                    from = end + 1
                }
            }
        }
        for range in lines {
            if let line = parse(buffer[buffer.startIndex + range.lowerBound
                ..< buffer.startIndex + range.upperBound]) {
                body(line)
            }
        }
    }

    private static func lineStart(_ base: UnsafeRawPointer, before offset: Int) -> Int {
        var index = offset
        while index > 0, base.load(fromByteOffset: index - 1, as: UInt8.self) != 0x0A {
            index -= 1
        }
        return index
    }

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    private static func parseDate(_ text: String) -> Date? {
        let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return (try? fractional.parse(text)) ?? (try? Date.ISO8601FormatStyle().parse(text))
    }
}

private struct RawLine: Decodable {
    let type: String?
    let timestamp: String?
    let requestId: String?
    let message: RawMessage?
    let quotaLimits: RawQuota?
}

private struct RawMessage: Decodable {
    let id: String?
    let model: String?
    let usage: RawUsage?
}

private struct RawUsage: Decodable {
    let inputTokens: Int?
    let outputTokens: Int?
    let cacheCreationInputTokens: Int?
    let cacheReadInputTokens: Int?
    let cacheCreation: RawCacheCreation?
}

private struct RawCacheCreation: Decodable {
    /// `ephemeral_1h_input_tokens`: convertFromSnakeCase capitalizes "1h" to "1H".
    let ephemeral1HInputTokens: Int?
}

private struct RawQuota: Decodable {
    let rateLimitType: String?
    let resetsAt: TimeInterval?
}
