import Foundation

@testable import NotchCore

/// Codex rollout lines trimmed from real files: same keys and nesting, no content.
enum RolloutFixtures {
    static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// 2026-12-17T12:00:00Z
    static let now = Date(timeIntervalSince1970: 1_797_508_800)

    static func iso(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    static func codexTokenCount(
        at date: Date,
        total: Int,
        input: Int = 1000,
        cached: Int = 800,
        output: Int = 50,
        primary: Double? = 3,
        secondary: Double? = 15,
        resetsAt: Date = now.addingTimeInterval(3600),
        planType: String = "team"
    ) -> String {
        let window = { (percent: Double?, minutes: Int) -> String in
            guard let percent else { return "null" }
            return #"{"used_percent":\#(percent),"window_minutes":\#(minutes),"#
                + #""resets_at":\#(Int(resetsAt.timeIntervalSince1970))}"#
        }
        return #"{"timestamp":"\#(iso(date))","type":"event_msg","payload":{"type":"token_count","#
            + #""info":{"total_token_usage":{"input_tokens":\#(total),"cached_input_tokens":0,"#
            + #""cache_write_input_tokens":0,"output_tokens":0,"reasoning_output_tokens":0,"#
            + #""total_tokens":\#(total)},"last_token_usage":{"input_tokens":\#(input),"#
            + #""cached_input_tokens":\#(cached),"cache_write_input_tokens":0,"#
            + #""output_tokens":\#(output),"reasoning_output_tokens":10,"#
            + #""total_tokens":\#(input + output)},"model_context_window":258400},"#
            + #""rate_limits":{"limit_id":"codex","limit_name":null,"#
            + #""primary":\#(window(primary, 300)),"secondary":\#(window(secondary, 10080)),"#
            + #""credits":{"has_credits":false,"unlimited":false,"balance":null},"#
            + #""plan_type":"\#(planType)","rate_limit_reached_type":null}}}"#
    }

    static func codexTurnContext(at date: Date, model: String = "gpt-5.5") -> String {
        #"{"timestamp":"\#(iso(date))","type":"turn_context","#
            + #""payload":{"turn_id":"t","cwd":"/tmp","model":"\#(model)","effort":"medium"}}"#
    }

    static func codexSessionMeta(at date: Date) -> String {
        #"{"timestamp":"\#(iso(date))","type":"session_meta","payload":{"id":"x","cwd":"/tmp"}}"#
    }

    static func temporaryDirectory() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("roll-" + UUID().uuidString.prefix(8))
    }

    /// Lines are newline-terminated unless `unterminated` is given, which is appended as is.
    static func write(
        _ lines: [String],
        unterminated: String = "",
        to url: URL,
        modified: Date = now
    ) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let text = lines.map { $0 + "\n" }.joined() + unterminated
        try Data(text.utf8).write(to: url)
        try touch(url, modified: modified)
    }

    static func append(_ text: String, to url: URL, modified: Date = now) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
        try touch(url, modified: modified)
    }

    static func touch(_ url: URL, modified: Date) throws {
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }
}
