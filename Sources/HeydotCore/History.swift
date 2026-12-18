import Foundation

public struct HistorySession: Identifiable, Equatable, Sendable {
    public var id: String { sessionId }
    public let sessionId: String
    public let fileURL: URL
    public var cwd: String
    public var name: String
    public var lastPrompt: String?
    public var model: String?
    public var lastActive: Date
    public var bytes: Int64
    public var branch: String? = nil
    public var firstAt: Date? = nil
    public var lastAt: Date? = nil
    public var firstPrompt: String? = nil
    public var permissionMode: String? = nil
    /// Its first command was /clear: it continues the conversation that ran just before it.
    public var startsWithClear = false
    public var shortId: String { String(sessionId.prefix(8)) }
    public var duration: TimeInterval? { firstAt.flatMap { f in lastAt.map { $0.timeIntervalSince(f) } } }
    /// Opened and closed without a reply from Claude. Small files are read whole, so "no model
    /// seen" is reliable for them.
    public var isEmpty: Bool { model == nil && bytes < Int64(HistoryScanner.chunk) }
    /// Holds nothing but the /clear that started it, like the twin a Clear then Undo leaves behind.
    public var isClearOnly: Bool { startsWithClear && lastPrompt == nil && model == nil }
}

/// Reads only the head and tail of each transcript (they can be tens of MB) and caches by
/// mtime+size, so rescanning a few hundred sessions every minute costs almost nothing.
public final class HistoryScanner: @unchecked Sendable {
    private let paths: ClaudePaths
    private var cache: [URL: (stamp: String, session: HistorySession)] = [:]
    private let lock = NSLock()
    static let chunk = 128 * 1024

    public init(paths: ClaudePaths) { self.paths = paths }

    public func scan() -> [HistorySession] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let projects = (try? fm.contentsOfDirectory(at: paths.projectsDir, includingPropertiesForKeys: nil)) ?? []
        var out: [HistorySession] = []
        lock.lock(); defer { lock.unlock() }
        var fresh: [URL: (String, HistorySession)] = [:]
        for dir in projects {
            let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)) ?? []
            for url in files where url.pathExtension == "jsonl" {
                guard let v = try? url.resourceValues(forKeys: Set(keys)),
                      let mtime = v.contentModificationDate else { continue }
                let size = Int64(v.fileSize ?? 0)
                let stamp = "\(mtime.timeIntervalSince1970)-\(size)"
                let s: HistorySession
                if let c = cache[url], c.stamp == stamp { s = c.session }
                else if let parsed = Self.parse(url: url, mtime: mtime, size: size, folderSlug: dir.lastPathComponent) { s = parsed }
                else { continue }
                fresh[url] = (stamp, s)
                out.append(s)
            }
        }
        cache = fresh
        // A moved or renamed project can leave the same session in two project folders: the conversation in one, and a few
        // state lines Claude Code wrote under the old path in the other. The bigger copy holds the conversation.
        var best: [String: HistorySession] = [:]
        for s in out where s.bytes > best[s.sessionId]?.bytes ?? -1 { best[s.sessionId] = s }
        return best.values.sorted { $0.lastActive > $1.lastActive }
    }

    /// Claude Code names a project's folder after its path with "/" turned into "-", so "agent-deck" can't be told
    /// from "agent/deck". The longest part that still exists is the path; the rest is the folder's own name.
    static func folder(fromSlug slug: String) -> String {
        guard slug.hasPrefix("-") else { return slug }
        var path = "", rest = slug.dropFirst().split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        var isDir: ObjCBool = false
        while rest.count > 1, FileManager.default.fileExists(atPath: path + "/" + rest[0], isDirectory: &isDir), isDir.boolValue {
            path += "/" + rest.removeFirst()
        }
        return path + "/" + rest.joined(separator: "-")
    }

    static func parse(url: URL, mtime: Date, size: Int64, folderSlug: String) -> HistorySession? {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        let head = (try? fh.read(upToCount: chunk)) ?? Data()
        var tail = Data()
        if size > Int64(chunk) {
            try? fh.seek(toOffset: UInt64(max(Int64(chunk), size - Int64(chunk))))
            tail = (try? fh.readToEnd()) ?? Data()
            // Claude Code writes a 100 KB+ prompt snapshot after a reply, which can push every reply
            // (and so the model and last-active time) out of the tail. Look further back then.
            if size > 2 * Int64(chunk), tail.range(of: Data(#""type":"assistant""#.utf8)) == nil {
                try? fh.seek(toOffset: UInt64(max(Int64(chunk), size - 2_000_000)))
                tail = (try? fh.readToEnd()) ?? tail
            }
        }
        return parse(chunks: [head, tail], sessionId: url.deletingPathExtension().lastPathComponent,
                     url: url, mtime: mtime, size: size, folderSlug: folderSlug)
    }

    /// Later lines win, so pass chunks in file order.
    static func parse(chunks: [Data], sessionId: String, url: URL, mtime: Date, size: Int64, folderSlug: String) -> HistorySession? {
        var cwd: String?, custom: String?, agent: String?, ai: String?, prompt: String?, model: String?, branch: String?
        var firstAt: Date?, lastAt: Date?, typed: String?, firstPrompt: String?, mode: String?, firstCommand: String?
        for chunk in chunks {
            for line in chunk.split(separator: UInt8(ascii: "\n")) {
                // Older Claude Code versions wrote subagent turns into the main file.
                guard let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any], o["isSidechain"] as? Bool != true else { continue }
                if cwd == nil, let c = o["cwd"] as? String { cwd = c }
                if let b = o["gitBranch"] as? String, !b.isEmpty, b != "HEAD" { branch = b }
                // Newer Claude Code versions also stamp the mode on each prompt line.
                if o["type"] as? String == "user", let m = o["permissionMode"] as? String, !m.isEmpty { mode = m }
                if let t = o["type"] as? String, t == "user" || t == "assistant",
                   let ts = (o["timestamp"] as? String).flatMap(Date.iso) {
                    firstAt = firstAt ?? ts
                    lastAt = ts
                }
                switch o["type"] as? String {
                case "custom-title": custom = (o["customTitle"] as? String) ?? custom
                case "agent-name": agent = (o["agentName"] as? String) ?? agent
                case "ai-title": ai = (o["aiTitle"] as? String) ?? ai
                case "last-prompt": prompt = (o["lastPrompt"] as? String).map(Conversation.readable) ?? prompt
                case "permission-mode": mode = (o["permissionMode"] as? String) ?? mode
                case "assistant":
                    if let m = (o["message"] as? [String: Any])?["model"] as? String, m != "<synthetic>" { model = m }
                case "user":
                    // Claude Code writes its last-prompt line only now and then, so the last real prompt wins over it.
                    if let c = (o["message"] as? [String: Any])?["content"] as? String, o["isMeta"] as? Bool != true {
                        if let cmd = Conversation.command(c) { firstCommand = firstCommand ?? cmd }
                        else if !Conversation.notPrompt.contains(where: c.hasPrefix), !c.hasPrefix("[Request interrupted") {
                            let text = Conversation.readable(c)
                            typed = text
                            firstPrompt = firstPrompt ?? text
                        }
                    }
                    // /model's reply ("Set model to `Sonnet 5.5`") counts before the next reply does.
                    if let c = (o["message"] as? [String: Any])?["content"] as? String,
                       let r = c.range(of: "<local-command-stdout>Set model to `"),
                       let name = c[r.upperBound...].split(separator: "`").first {
                        model = "claude-" + name.lowercased().replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: ".", with: "-")
                    }
                default: break
                }
            }
        }
        let p = (typed ?? prompt)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = [custom, agent, ai, p.map { String($0.prefix(60)) }]
            .compactMap { $0 }.first { !$0.isEmpty } ?? String(sessionId.prefix(8))
        return HistorySession(sessionId: sessionId, fileURL: url, cwd: cwd ?? Self.folder(fromSlug: folderSlug), name: name,
                              lastPrompt: p, model: model, lastActive: mtime, bytes: size,
                              branch: branch, firstAt: firstAt, lastAt: lastAt,
                              firstPrompt: firstPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), permissionMode: mode,
                              startsWithClear: firstCommand == "/clear")
    }

    /// Renames a closed session the way Claude Code's /rename does: `custom-title` and `agent-name` lines at the end.
    /// A resumed session takes its name from `agent-name`, so without it the old name comes back.
    public static func rename(_ s: HistorySession, to name: String) throws {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        let json = { (o: [String: String]) in try JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes]) }
        let line = try json(["type": "custom-title", "customTitle": title, "sessionId": s.sessionId]) + Data([UInt8(ascii: "\n")])
            + json(["type": "agent-name", "agentName": title, "sessionId": s.sessionId])
        let fh = try FileHandle(forUpdating: s.fileURL)
        defer { try? fh.close() }
        let end = try fh.seekToEnd()
        var prefix = Data()
        if end > 0 {
            try fh.seek(toOffset: end - 1)
            if try fh.read(upToCount: 1) != Data([UInt8(ascii: "\n")]) { prefix = Data([UInt8(ascii: "\n")]) }
        }
        try fh.seekToEnd()
        try fh.write(contentsOf: prefix + line + Data([UInt8(ascii: "\n")]))
    }

    /// Transcript first: if that fails nothing else is touched.
    public static func trash(_ s: HistorySession, paths: ClaudePaths) throws -> [Leftovers.Moved] {
        let all = Leftovers.allPaths(s, paths)
        var landed: NSURL?
        try FileManager.default.trashItem(at: s.fileURL, resultingItemURL: &landed)
        let rest = Leftovers.moveToTrash(all.filter { $0 != s.fileURL }).moved
        return (landed.map { [(s.fileURL, $0 as URL)] } ?? []) + rest
    }
}

public enum ActiveRange: String, CaseIterable, Identifiable, Sendable {
    case any = "Any time", today = "Today", week = "Last 7 days", olderThanWeek = "Older than 7 days", olderThanMonth = "Older than 30 days"
    public var id: String { rawValue }

    public func matches(_ d: Date) -> Bool {
        let now = Date(), calendar = Calendar.current
        let age = now.timeIntervalSince(d)
        switch self {
        case .any: return true
        case .today: return calendar.isDate(d, inSameDayAs: now)
        case .week: return age <= 7 * 86400
        case .olderThanWeek: return age > 7 * 86400
        case .olderThanMonth: return age > 30 * 86400
        }
    }
}

public struct SessionDetail: Equatable, Sendable {
    public var prompts = 0
    public var lastReply: String?
    public var firstAt: Date?
    public var lastAt: Date?
    public var tokens = 0
    public var duration: TimeInterval? { firstAt.flatMap { f in lastAt.map { $0.timeIntervalSince(f) } } }

    public static func load(_ url: URL) -> SessionDetail {
        guard let data = try? Data(contentsOf: url) else { return SessionDetail() }
        return parse(data)
    }

    /// The first line of Claude's latest reply. Only the end of the transcript is read, so long sessions stay quick.
    public static func lastReplyLine(_ url: URL, tail: UInt64 = 512 * 1024) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > tail ? size - tail : 0)
        guard let reply = parse(h.readDataToEndOfFile()).lastReply else { return nil }
        let line = reply.split(separator: "\n").map { Conversation.plain(String($0)).trimmingCharacters(in: CharacterSet(charactersIn: " #>-")) }.first { !$0.isEmpty } ?? ""
        return line.isEmpty ? nil : line.count > 140 ? String(line.prefix(139)) + "…" : line
    }

    /// The tool call still waiting for its result at the end of the transcript: what a prompt in the terminal asks
    /// about. Claude Code writes the call before it asks.
    public static func pendingTool(_ url: URL, tail: UInt64 = 256 * 1024) -> (tool: String, summary: String)? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > tail ? size - tail : 0)
        var open: [(id: String, tool: String, input: [String: Any])] = []
        for line in h.readDataToEndOfFile().split(separator: UInt8(ascii: "\n")) {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any], o["isSidechain"] as? Bool != true,
                  let parts = (o["message"] as? [String: Any])?["content"] as? [[String: Any]] else { continue }
            for p in parts {
                if p["type"] as? String == "tool_use", let id = p["id"] as? String, let name = p["name"] as? String {
                    open.append((id, name, p["input"] as? [String: Any] ?? [:]))
                } else if p["type"] as? String == "tool_result", let id = p["tool_use_id"] as? String {
                    open.removeAll { $0.id == id }
                }
            }
        }
        return open.last.map { ($0.tool, ApprovalRequest.summary(tool: $0.tool, input: $0.input)) }
    }

    /// How the newest call of `tool` with this summary ended: ran (answers too, for a question), or turned down.
    /// nil while it has no result yet or can't be found.
    public static func outcome(_ url: URL, tool: String, summary: String, tail: UInt64 = 512 * 1024) -> (ran: Bool, answers: [String: String]?)? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > tail ? size - tail : 0)
        var id: String?, result: (ran: Bool, answers: [String: String]?)?
        for line in h.readDataToEndOfFile().split(separator: UInt8(ascii: "\n")) {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let parts = (o["message"] as? [String: Any])?["content"] as? [[String: Any]] else { continue }
            for p in parts {
                if p["type"] as? String == "tool_use", p["name"] as? String == tool, let i = p["id"] as? String,
                   tool != "Bash" || ApprovalRequest.summary(tool: tool, input: p["input"] as? [String: Any] ?? [:]).prefix(4000) == summary.prefix(4000) {
                    (id, result) = (i, nil)
                } else if p["type"] as? String == "tool_result", let i = p["tool_use_id"] as? String, i == id {
                    let text = (p["content"] as? String)
                        ?? (p["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: "\n") ?? ""
                    let rejected = text.contains("doesn't want to proceed") || text.contains("tool use was rejected")
                    result = (!rejected, (o["toolUseResult"] as? [String: Any])?["answers"] as? [String: String])
                }
            }
        }
        return result
    }

    static func parse(_ data: Data, since: Date? = nil) -> SessionDetail {
        var d = SessionDetail()
        var seen = Set<String>()
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any], o["isSidechain"] as? Bool != true else { continue }
            let type = o["type"] as? String
            guard type == "user" || type == "assistant" else { continue }
            let ts = (o["timestamp"] as? String).flatMap(Date.iso)
            if let ts {
                d.firstAt = d.firstAt ?? ts
                d.lastAt = ts
            }
            let msg = o["message"] as? [String: Any]
            if type == "user" {
                // Real prompts only: tool results also arrive as "user" lines, as content arrays.
                if msg?["content"] is String, o["isMeta"] as? Bool != true { d.prompts += 1 }
                continue
            }
            let inWindow = since.map { s in ts.map { $0 >= s } ?? false } ?? true
            if inWindow, let id = msg?["id"] as? String, seen.insert(id).inserted, let u = msg?["usage"] as? [String: Any] {
                d.tokens += ["input_tokens", "output_tokens", "cache_creation_input_tokens"].reduce(0) { $0 + ((u[$1] as? NSNumber)?.intValue ?? 0) }
            }
            if let parts = msg?["content"] as? [[String: Any]],
               let text = parts.last(where: { $0["type"] as? String == "text" })?["text"] as? String,
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                d.lastReply = text
            }
        }
        return d
    }
}

/// Tokens per project folder since a date. Reads whole transcripts, but only those touched since then.
public enum ProjectUsage {
    public struct Entry: Identifiable, Equatable, Sendable {
        public let folder: String
        public let tokens: Int
        public var id: String { folder }
    }

    public static func load(_ sessions: [HistorySession], since: Date) -> [Entry] {
        var by: [String: Int] = [:]
        for s in sessions where s.lastActive >= since {
            guard let data = try? Data(contentsOf: s.fileURL) else { continue }
            let n = SessionDetail.parse(data, since: since).tokens
            if n > 0 { by[ClaudeCLI.project(s.cwd), default: 0] += n }
        }
        return by.map { Entry(folder: $0.key, tokens: $0.value) }.sorted { $0.tokens > $1.tokens }
    }
}

public struct Conversation: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case prompt, reply, tool, command }
    public struct Entry: Identifiable, Equatable, Sendable {
        public let id: Int
        public let kind: Kind
        public let text: String
        public let at: Date?
        /// A tool call whose result was an error (a command that failed, a call you turned down).
        public var failed = false
    }
    public struct File: Identifiable, Equatable, Sendable {
        public var id: String { path }
        public let path: String
        public let created: Bool
    }

    public var entries: [Entry] = []
    public var files: [File] = []
    public var dropped = 0

    static let maxText = 1500
    static let notPrompt = ["<local-command-", "<command-", "<system-reminder>", "<bash-", "<user-memory-input>", "<task-notification>"]
    static let editTools: Set<String> = ["Edit", "MultiEdit", "Write", "NotebookEdit"]

    /// Reads a transcript as it grows: each `read()` parses only the lines added since the last one.
    public struct Reader: Sendable {
        public let url: URL
        private var offset: UInt64 = 0
        private var entries: [Entry] = []
        private var order: [String] = []
        private var created = Set<String>()
        /// Tool call id → its entry, so the result that comes later can mark it.
        private var toolEntries: [String: Int] = [:]

        public init(url: URL) { self.url = url }

        public var conversation: Conversation {
            var c = Conversation()
            c.dropped = max(0, entries.count - limit)
            c.entries = Array(entries.suffix(limit))
            c.files = order.map { File(path: $0, created: created.contains($0)) }
            return c
        }

        private let limit = 300

        public mutating func read() {
            guard let fh = try? FileHandle(forReadingFrom: url) else { return }
            defer { try? fh.close() }
            // A file shorter than what was read was rewritten, not appended to: start over.
            if let end = try? fh.seekToEnd(), end < offset { self = Reader(url: url) }
            guard (try? fh.seek(toOffset: offset)) != nil, let data = try? fh.readToEnd(), !data.isEmpty,
                  let lastNewline = data.lastIndex(of: UInt8(ascii: "\n")) else { return }
            // A line still being written has no newline yet; it's read next time.
            let complete = data[data.startIndex...lastNewline]
            offset += UInt64(complete.count)
            parse(complete)
        }

        private mutating func add(_ kind: Kind, _ text: String, _ at: Date?) {
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return }
            entries.append(Entry(id: entries.count, kind: kind, text: t.count > maxText ? String(t.prefix(maxText)) + "…" : t, at: at))
        }

        private mutating func parse(_ data: Data) {
            for line in data.split(separator: UInt8(ascii: "\n")) {
                guard let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                      o["isSidechain"] as? Bool != true else { continue }
                let type = o["type"] as? String
                guard type == "user" || type == "assistant" else { continue }
                let at = (o["timestamp"] as? String).flatMap(Date.iso)
                let content = (o["message"] as? [String: Any])?["content"]
                if type == "user" {
                    if let r = o["toolUseResult"] as? [String: Any], r["type"] as? String == "create", let p = r["filePath"] as? String { created.insert(p) }
                    for part in content as? [[String: Any]] ?? [] where part["type"] as? String == "tool_result" {
                        guard let id = part["tool_use_id"] as? String, let i = toolEntries[id] else { continue }
                        if part["is_error"] as? Bool == true { entries[i].failed = true }
                        // The question showed with its tool line; your answer shows as yours.
                        if let a = (o["toolUseResult"] as? [String: Any])?["answers"] as? [String: String], !a.isEmpty {
                            add(.prompt, a.values.sorted().joined(separator: "\n"), at)
                        }
                    }
                    guard o["isMeta"] as? Bool != true, o["isCompactSummary"] as? Bool != true else { continue }
                    let text: String
                    if let s = content as? String { text = s }
                    else if let parts = content as? [[String: Any]], !parts.contains(where: { $0["type"] as? String == "tool_result" }) {
                        text = parts.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
                    } else { continue }
                    if let cmd = command(text) { add(.command, cmd, at) }
                    else if text.hasPrefix("[Request interrupted") { add(.command, "Interrupted", at) }
                    else if !notPrompt.contains(where: text.hasPrefix) { add(.prompt, withoutPasteTags(text), at) }
                    continue
                }
                for part in content as? [[String: Any]] ?? [] {
                    switch part["type"] as? String {
                    case "text": add(.reply, part["text"] as? String ?? "", at)
                    case "tool_use":
                        let name = part["name"] as? String ?? "Tool"
                        let input = part["input"] as? [String: Any] ?? [:]
                        if editTools.contains(name), let p = (input["file_path"] ?? input["notebook_path"]) as? String, !order.contains(p) { order.append(p) }
                        add(.tool, toolLine(name, input), at)
                        if let id = part["id"] as? String { toolEntries[id] = entries.count - 1 }
                    default: break
                    }
                }
            }
        }
    }

    /// Inline markdown as plain words: `code`, **bold**, *italic*, [text](link).
    public static func plain(_ text: String) -> String {
        guard let a = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { return text }
        return String(a.characters)
    }

    private static let pasted = #"<pasted_content[^>]*>([\s\S]*?)(</pasted_content>|$)"#

    /// A prompt as words: text pasted into it is wrapped in `<pasted_content id="…">` tags. What you typed around a
    /// paste names it best; a prompt that is only a paste shows the pasted text.
    public static func readable(_ text: String) -> String {
        guard text.contains("<pasted_content") else { return text }
        let outside = text.replacingOccurrences(of: pasted, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        if !outside.isEmpty { return outside }
        return withoutPasteTags(text)
    }

    static func withoutPasteTags(_ text: String) -> String {
        text.replacingOccurrences(of: #"</?pasted_content[^>]*>"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// "<command-name>/clear</command-name>…" → "/clear"; other tags are output, not prompts.
    static func command(_ text: String) -> String? {
        guard let r = text.range(of: "<command-name>"), let e = text.range(of: "</command-name>", range: r.upperBound..<text.endIndex) else { return nil }
        let name = String(text[r.upperBound..<e.lowerBound])
        let args = text.range(of: "<command-args>").flatMap { a in
            text.range(of: "</command-args>", range: a.upperBound..<text.endIndex).map { String(text[a.upperBound..<$0.lowerBound]) }
        } ?? ""
        return args.isEmpty ? name : "\(name) \(args)"
    }

    static func toolLine(_ name: String, _ input: [String: Any]) -> String {
        let firstLine = { (s: String) in s.split(separator: "\n").first.map(String.init) ?? s }
        let detail: String?
        if let p = (input["file_path"] ?? input["notebook_path"]) as? String { detail = (p as NSString).lastPathComponent }
        else if let c = input["command"] as? String { detail = firstLine(c) }
        else if let d = input["description"] as? String { detail = d }
        else if let qs = input["questions"] as? [[String: Any]], let q = qs.first?["question"] as? String { detail = q }
        else if let q = (input["pattern"] ?? input["query"] ?? input["url"] ?? input["prompt"]) as? String { detail = firstLine(q) }
        else { detail = nil }
        guard let detail, !detail.isEmpty else { return name }
        return "\(name) · \(detail.count > 120 ? String(detail.prefix(120)) + "…" : detail)"
    }
}

extension Date {
    /// Claude Code's timestamps: ISO 8601, with or without fractional seconds.
    static func iso(_ s: String) -> Date? { try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(s) }
}
