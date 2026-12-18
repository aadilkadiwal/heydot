import Foundation

/// Every prompt answer and every wait, one JSON line each in ~/.claude/heydot/activity.jsonl, kept 30 days.
/// Only Heydot's own records: rules Claude Code applies by itself never reach it.
public struct LogEntry: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case answer, wait }
    public enum Via: String, Codable, Sendable { case menu, details, notch, notification, terminal, rule }

    public var id: String { "\(kind.rawValue)-\(sessionId)-\(at.timeIntervalSince1970)" }
    public let kind: Kind
    public let at: Date
    /// When the prompt arrived or the session started waiting.
    public let since: Date
    public let sessionId: String
    public let name: String
    public let cwd: String
    public var tool: String?
    public var asked: String?
    public var answer: String?
    public var via: Via?
    public var risk: String?

    public init(kind: Kind, at: Date = Date(), since: Date, sessionId: String, name: String, cwd: String,
                tool: String? = nil, asked: String? = nil, answer: String? = nil, via: Via? = nil, risk: String? = nil) {
        (self.kind, self.at, self.since, self.sessionId, self.name, self.cwd) = (kind, at, since, sessionId, name, cwd)
        (self.tool, self.asked, self.answer, self.via, self.risk) = (tool, asked, answer, via, risk)
    }

    public var waited: TimeInterval { max(0, at.timeIntervalSince(since)) }
}

public struct ActivityLog: Sendable {
    public let url: URL
    static let keep: TimeInterval = 30 * 86400

    public init(paths: ClaudePaths) { url = paths.appDir.appendingPathComponent("activity.jsonl") }

    // Appends run in parallel background tasks, and load may rewrite the file: one at a time, or lines get lost.
    private static let lock = NSLock()

    public func append(_ e: LogEntry) {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        guard var line = try? enc.encode(e) else { return }
        line.append(UInt8(ascii: "\n"))
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: line)
        } else {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? line.write(to: url)
        }
    }

    /// Oldest first. Rewrites the file without entries past 30 days once it has some.
    public func load() -> [LogEntry] {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        guard let data = try? Data(contentsOf: url) else { return [] }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        let all = data.split(separator: UInt8(ascii: "\n")).compactMap { try? dec.decode(LogEntry.self, from: Data($0)) }
        let cutoff = Date().addingTimeInterval(-Self.keep)
        let kept = all.filter { $0.at >= cutoff }
        if kept.count < all.count {
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .secondsSince1970
            let out = kept.compactMap { try? enc.encode($0) }.reduce(into: Data()) { $0.append($1); $0.append(UInt8(ascii: "\n")) }
            try? out.write(to: url, options: .atomic)
        }
        return kept
    }

    public static func csv(_ entries: [LogEntry]) -> String {
        // Commands come from Claude: a cell starting = + - @ would run as a formula in a spreadsheet app.
        func cell(_ s: String?) -> String {
            let v = s ?? ""
            let safe = v.first.map { "=+-@\t\r".contains($0) } == true ? "'" + v : v
            return "\"\(safe.replacingOccurrences(of: "\"", with: "\"\""))\""
        }
        // Local time with its offset, as the app shows it.
        let time = ISO8601DateFormatter()
        time.timeZone = .current
        let rows = entries.map { e in
            [time.string(from: e.at), e.kind.rawValue, e.name, e.cwd, e.tool ?? "", e.asked ?? "", e.answer ?? "", e.via?.rawValue ?? "", e.risk ?? "",
             String(Int(e.waited))].map(cell).joined(separator: ",")
        }
        return (["Time,Kind,Session,Folder,Tool,Asked,Answer,Answered from,Risk,Waited (s)"] + rows).joined(separator: "\n") + "\n"
    }
}

public struct WeekSummary: Equatable, Sendable {
    public var answered = 0
    public var answeredHere = 0
    public var medianAnswer: TimeInterval?
    public var waitedOnYou: TimeInterval = 0
    public var limitHits = 0
    public var busiest: (folder: String, share: Double)?
    public var usualRunOut: DateComponents?

    public static func == (a: WeekSummary, b: WeekSummary) -> Bool {
        a.answered == b.answered && a.answeredHere == b.answeredHere && a.medianAnswer == b.medianAnswer && a.waitedOnYou == b.waitedOnYou
            && a.limitHits == b.limitHits && a.busiest?.folder == b.busiest?.folder && a.usualRunOut == b.usualRunOut
    }

    public static func compute(_ log: [LogEntry], samples: [UsageSample], projects: [ProjectUsage.Entry], now: Date = Date()) -> WeekSummary {
        let since = now.addingTimeInterval(-7 * 86400)
        let week = log.filter { $0.at >= since }
        var s = WeekSummary()
        let answers = week.filter { $0.kind == .answer && $0.via != .rule }
        s.answered = answers.count
        s.answeredHere = answers.filter { $0.via != .terminal }.count
        let times = answers.map(\.waited).sorted()
        if !times.isEmpty { s.medianAnswer = times.count % 2 == 1 ? times[times.count / 2] : (times[times.count / 2 - 1] + times[times.count / 2]) / 2 }
        s.waitedOnYou = week.filter { $0.kind == .wait || $0.via != .rule }.reduce(0) { $0 + $1.waited }
        let hits = runOuts(samples.filter { $0.at >= since })
        s.limitHits = hits.count
        if hits.count >= 2 {
            let cal = Calendar.current
            let slots = Dictionary(grouping: hits) { [cal.component(.weekday, from: $0), cal.component(.hour, from: $0)] }
            if let top = slots.max(by: { $0.value.count < $1.value.count }), top.value.count >= 2 {
                s.usualRunOut = DateComponents(hour: top.key[1], weekday: top.key[0])
            } else if let hour = Dictionary(grouping: hits, by: { cal.component(.hour, from: $0) }).max(by: { $0.value.count < $1.value.count }), hour.value.count >= 2 {
                s.usualRunOut = DateComponents(hour: hour.key)
            }
        }
        let total = projects.reduce(0) { $0 + $1.tokens }
        if let top = projects.first, total > 0 { s.busiest = (top.folder, Double(top.tokens) / Double(total)) }
        return s
    }

    /// The moments the 5-hour limit reached 100%: each rise to full after being below it.
    static func runOuts(_ samples: [UsageSample]) -> [Date] {
        var out: [Date] = [], wasFull = false
        for x in samples.filter({ $0.key == "five_hour" }).sorted(by: { $0.at < $1.at }) {
            let full = x.percent >= LimitWindow.full
            if full && !wasFull { out.append(x.at) }
            wasFull = full
        }
        return out
    }
}
