import Foundation

public struct RecentUse: Equatable, Sendable {
    public var tokens: [String: Int] = [:]
    public var activeMinutes = Set<Int>()
    public var stoppedAtLimit = Set<String>()

    public init() {}

    /// What one transcript has said so far, kept between calls so only the lines added since are parsed.
    struct FileState {
        var offset: UInt64 = 0
        var seen = Set<String>()
        var uses: [(at: Date, tokens: Int)] = []
        var stopped = false
    }

    private final class Cache: @unchecked Sendable {
        let lock = NSLock()
        var files: [URL: FileState] = [:]
    }
    private static let cache = Cache()

    // ponytail: a new or rewritten transcript starts from its last 4 MB; a session writing more than that in an hour is undercounted.
    public static func load(_ files: [String: URL], since: Date) -> RecentUse {
        cache.lock.lock(); defer { cache.lock.unlock() }
        var r = RecentUse()
        for (id, url) in files {
            let state = read(url, after: cache.files[url])
            cache.files[url] = state
            for u in state.uses where u.at >= since {
                r.tokens[id, default: 0] += u.tokens
                r.activeMinutes.insert(Int(u.at.timeIntervalSince1970 / 60))
            }
            if state.stopped { r.stoppedAtLimit.insert(id) }
        }
        cache.files = cache.files.filter { url, _ in files.values.contains(url) }
        return r
    }

    static func read(_ url: URL, after old: FileState?) -> FileState {
        guard let h = try? FileHandle(forReadingFrom: url) else { return old ?? FileState() }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        // Same size: nothing new. Smaller: rewritten, so start over.
        var state = old.flatMap { $0.offset <= size ? $0 : nil } ?? FileState(offset: size > 4_000_000 ? size - 4_000_000 : 0)
        guard state.offset < size else { return state }
        try? h.seek(toOffset: state.offset)
        guard let data = try? h.readToEnd(), let last = data.lastIndex(of: UInt8(ascii: "\n")) else { return state }
        // A line still being written has no newline yet; it's read next time.
        let complete = data[data.startIndex...last]
        state.offset += UInt64(complete.count)
        for line in complete.split(separator: UInt8(ascii: "\n")) {
            guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            let msg = o["message"] as? [String: Any]
            switch o["type"] as? String {
            case "assistant": state.stopped = o["error"] as? String == "rate_limit"
            case "user" where o["isMeta"] as? Bool != true && !isToolResult(msg): state.stopped = false
            default: continue
            }
            guard let ts = (o["timestamp"] as? String).flatMap(Date.iso), let u = msg?["usage"] as? [String: Any] else { continue }
            if let mid = msg?["id"] as? String, !state.seen.insert(mid).inserted { continue }
            let n = ["input_tokens", "output_tokens", "cache_creation_input_tokens"].reduce(0) { $0 + ((u[$1] as? NSNumber)?.intValue ?? 0) }
            if n > 0 { state.uses.append((ts, n)) }
        }
        // Only the last hour is ever asked for; keep a little more.
        let keep = Date().addingTimeInterval(-2 * 3600)
        state.uses.removeAll { $0.at < keep }
        return state
    }

    static func isToolResult(_ msg: [String: Any]?) -> Bool {
        (msg?["content"] as? [[String: Any]])?.contains { $0["type"] as? String == "tool_result" } ?? false
    }
}

// The account's numbers cover every Mac on the login, this Mac's transcripts only this Mac,
// so a rise with no reply written here came from somewhere else.
public enum SharedUse {
    public struct Split: Equatable, Sendable {
        public var mine = 0.0, others = 0.0
        public var total: Double { mine + others }
    }

    // ponytail: a rise while this Mac and another device were both busy counts as this Mac's, so other devices are undercounted then.
    public static func split(_ samples: [UsageSample], key: String, since: Date, activeMinutes: Set<Int>) -> Split {
        let s = samples.filter { $0.key == key }.sorted { $0.at < $1.at }
        var out = Split()
        for (a, b) in zip(s, s.dropFirst()) where b.at > since && b.percent > a.percent && Forecast.sameWindow(a.resetsAt, b.resetsAt) {
            // A reply at minute r belongs to the first reading from minute r - 1 on (the reading can land just before
            // the transcript line), so each reply is counted in one gap only.
            let minute = { (d: Date) in Int(d.timeIntervalSince1970 / 60) }
            let from = a.at < since ? minute(since) - 1 : minute(a.at) + 2, to = minute(b.at) + 1
            if from <= to, (from...to).contains(where: activeMinutes.contains) { out.mine += b.percent - a.percent }
            else { out.others += b.percent - a.percent }
        }
        return out
    }
}
