import Foundation

/// "Looks stuck": the same shell command failing the same way three times running, within 15 minutes.
/// Read from the end of the transcript, where each failed command's result says `is_error` and starts "Exit code N".
public struct Stuck: Equatable, Sendable {
    public let command: String
    public let error: String
    public let times: Int
    public let first: Date
    public let last: Date
    /// Same command and same error, so "Ignore" can last until the error changes.
    public var key: String { "\(command)\u{1F}\(Self.normalized(error))" }

    public static let repeats = 3
    static let window: TimeInterval = 15 * 60

    public static func check(_ url: URL, now: Date = Date(), tail: UInt64 = 1_000_000) -> Stuck? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > tail ? size - tail : 0)
        return check(h.readDataToEndOfFile(), now: now)
    }

    struct Run { let command: String; let failed: Bool; let error: String; let at: Date }

    static func check(_ data: Data, now: Date) -> Stuck? {
        var commands: [String: String] = [:], runs: [Run] = []
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any], o["isSidechain"] as? Bool != true else { continue }
            // A prompt you typed starts a new task: failures from the one before don't count against it.
            if o["type"] as? String == "user", o["isMeta"] as? Bool != true, Self.isPrompt((o["message"] as? [String: Any])?["content"]) {
                runs.removeAll()
                continue
            }
            guard let parts = (o["message"] as? [String: Any])?["content"] as? [[String: Any]] else { continue }
            let at = (o["timestamp"] as? String).flatMap(Date.iso) ?? now
            for p in parts {
                switch p["type"] as? String {
                case "tool_use" where p["name"] as? String == "Bash":
                    if let id = p["id"] as? String, let c = (p["input"] as? [String: Any])?["command"] as? String {
                        commands[id] = c.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                    }
                case "tool_result":
                    guard let id = p["tool_use_id"] as? String, let c = commands[id] else { continue }
                    let text = (p["content"] as? String)
                        ?? (p["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: "\n") ?? ""
                    runs.append(Run(command: c, failed: p["is_error"] as? Bool == true, error: errorLine(text), at: at))
                default: break
                }
            }
        }
        guard let last = runs.last, last.failed, now.timeIntervalSince(last.at) < window else { return nil }
        let same = runs.filter { $0.command == last.command }.suffix(repeats)
        guard same.count == repeats, same.allSatisfy({ $0.failed && normalized($0.error) == normalized(last.error) }),
              let first = same.first, last.at.timeIntervalSince(first.at) <= window else { return nil }
        return Stuck(command: last.command, error: last.error, times: repeats, first: first.at, last: last.at)
    }

    static func isPrompt(_ content: Any?) -> Bool {
        if content is String { return true }
        guard let parts = content as? [[String: Any]] else { return false }
        return !parts.isEmpty && !parts.contains { $0["type"] as? String == "tool_result" }
    }

    /// The line that names the failure: the first one that reads like an error, else the last line of output.
    static func errorLine(_ text: String) -> String {
        // Colour codes from tools like bat, npm or pytest would show as "[31m".
        let text = text.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("Exit code") }
        let hit = lines.first { $0.range(of: #"(?i)\b(error|fail(ed|ure)?|exception|expected|assert|cannot|not found|denied)\b"#, options: .regularExpression) != nil }
        let line = hit ?? lines.last ?? text.split(separator: "\n").first.map(String.init) ?? ""
        return line.count > 160 ? String(line.prefix(159)) + "…" : line
    }

    /// Numbers vary between runs (timings, counts, line numbers), so they don't make two errors different.
    static func normalized(_ s: String) -> String { s.replacingOccurrences(of: #"\d+"#, with: "#", options: .regularExpression) }
}
