import Foundation

/// Sent by `scripts/hook.py` as `{"kind": ..., "payload": <the hook's stdin JSON>}`.
public struct ApprovalRequest: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable { case permission, question, plan }
    public struct Option: Equatable, Sendable { public let label: String; public let description: String }
    public struct Question: Equatable, Sendable {
        public let question: String
        public let multiSelect: Bool
        public let options: [Option]
    }

    public let id: Int
    public let kind: Kind
    public let sessionId: String
    public let cwd: String
    public let toolName: String
    public let detail: String
    public let description: String?
    public let alwaysRules: [String]
    public var alwaysLabel: String? { alwaysRules.isEmpty ? nil : alwaysRules.joined(separator: ", ") }
    /// Folders Claude Code offers to allow for the rest of the session ("Yes, and always allow access to …").
    public let alwaysDirectories: [String]
    /// default, acceptEdits, plan, auto, bypassPermissions…
    public let permissionMode: String?
    public let questions: [Question]
    /// From the whole command: `detail` is cut to 4000 characters.
    public let risk: String?
    public let receivedAt = Date()
    /// When the hook stops waiting and Claude Code shows its own dialog instead (questions and plans only).
    public let movesToTerminalAt: Date?
    /// The user's own word when that's what made it risky.
    public var customRule: String? {
        guard let r = risk, r.hasPrefix(Risk.customPrefix) else { return nil }
        return String(r.dropFirst(Risk.customPrefix.count).dropLast())
    }

    private static let maxDetail = 4000


    public static func parse(_ data: Data, id: Int) -> ApprovalRequest? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let kind = (o["kind"] as? String).flatMap(Kind.init),
              let p = o["payload"] as? [String: Any],
              let sid = p["session_id"] as? String, !sid.isEmpty else { return nil }
        let tool = p["tool_name"] as? String ?? ""
        let input = p["tool_input"] as? [String: Any] ?? [:]
        let questions = kind == .question ? parseQuestions(input["questions"]) : []
        if kind == .question && questions.isEmpty { return nil }
        let detail: String
        var risk: String?
        let cwd = p["cwd"] as? String ?? ""
        switch kind {
        case .permission:
            detail = summary(tool: tool, input: input)
            if tool == "Bash" { risk = Risk.of(command: detail) }
            // Reading outside the project isn't risky: Claude Code offers to allow that folder, and so does the card.
            else if ["Edit", "MultiEdit", "Write", "NotebookEdit"].contains(tool),
                    let path = (input["file_path"] ?? input["notebook_path"]) as? String { risk = Risk.of(editing: path, cwd: cwd) }
        case .plan: detail = input["plan"] as? String ?? ""
        case .question: detail = ""
        }
        return ApprovalRequest(
            id: id, kind: kind,
            sessionId: sid, cwd: cwd, toolName: tool,
            detail: String(detail.prefix(maxDetail)),
            description: (input["description"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            alwaysRules: kind == .permission ? alwaysRules(p["permission_suggestions"]) : [],
            alwaysDirectories: kind == .permission ? directories(p["permission_suggestions"]) : [],
            permissionMode: p["permission_mode"] as? String,
            questions: questions,
            risk: risk,
            movesToTerminalAt: (o["wait"] as? NSNumber).map { Date().addingTimeInterval($0.doubleValue) }
        )
    }

    static func summary(tool: String, input: [String: Any]) -> String {
        func lines(_ prefix: String, _ text: Any?) -> [String] {
            ((text as? String) ?? "").split(separator: "\n", omittingEmptySubsequences: false).prefix(60).map { prefix + $0 }
        }
        if let cmd = input["command"] as? String { return cmd }
        if let path = (input["file_path"] ?? input["notebook_path"]) as? String {
            var out: [String] = []
            switch tool {
            case "Edit": out = lines("- ", input["old_string"]) + lines("+ ", input["new_string"])
            case "MultiEdit":
                for e in input["edits"] as? [[String: Any]] ?? [] { out += lines("- ", e["old_string"]) + lines("+ ", e["new_string"]) }
            case "Write": out = lines("+ ", input["content"])
            case "NotebookEdit": out = lines("+ ", input["new_source"])
            default: break
            }
            return ([path] + out).joined(separator: "\n")
        }
        if let url = input["url"] as? String { return url }
        if let qs = input["questions"] as? [[String: Any]], let q = qs.first?["question"] as? String {
            return qs.count > 1 ? "\(q) (+\(qs.count - 1) more)" : q
        }
        if tool == "ExitPlanMode" { return "Plan" }
        // Any other tool (an MCP server's, say): one "name: value" line per input, text shown as text.
        return input.keys.sorted().map { k in
            let v = input[k].flatMap { $0 as? String ?? (try? JSONSerialization.data(withJSONObject: $0, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]))
                .map { String(decoding: $0, as: UTF8.self) } } ?? ""
            return "\(k): \(v)"
        }.joined(separator: "\n")
    }

    /// "mcp__claude-artifacts__delete_artifact" reads as "delete artifact (claude-artifacts)".
    public static func title(tool: String) -> String {
        let parts = tool.components(separatedBy: "__")
        guard parts.count >= 3, parts[0] == "mcp" else { return tool }
        return "\(parts[2...].joined(separator: "__").replacingOccurrences(of: "_", with: " ")) (\(parts[1]))"
    }
    public var toolTitle: String { Self.title(tool: toolName) }

    private static func alwaysRules(_ suggestions: Any?) -> [String] {
        (suggestions as? [[String: Any]] ?? [])
            .filter { $0["type"] as? String == "addRules" && $0["behavior"] as? String == "allow" }
            .flatMap { $0["rules"] as? [[String: Any]] ?? [] }
            .compactMap { r -> String? in
                guard let name = r["toolName"] as? String else { return nil }
                let content = r["ruleContent"] as? String ?? ""
                return content.isEmpty ? name : "\(name)(\(content))"
            }
    }

    private static func directories(_ suggestions: Any?) -> [String] {
        (suggestions as? [[String: Any]] ?? []).filter { $0["type"] as? String == "addDirectories" }.flatMap { $0["directories"] as? [String] ?? [] }
    }

    private static func parseQuestions(_ raw: Any?) -> [Question] {
        var out: [Question] = []
        for q in raw as? [[String: Any]] ?? [] {
            guard let text = q["question"] as? String else { return [] }
            let options = (q["options"] as? [Any] ?? []).compactMap { o -> Option? in
                if let s = o as? String { return Option(label: s, description: "") }
                guard let d = o as? [String: Any], let l = d["label"] as? String else { return nil }
                return Option(label: l, description: d["description"] as? String ?? "")
            }
            guard !options.isEmpty else { return [] }
            out.append(Question(question: text, multiSelect: q["multiSelect"] as? Bool ?? false, options: options))
        }
        return out
    }
}

/// A heuristic: a command it doesn't flag isn't proven safe.
public enum Risk {
    // Matches only where a command starts, so `git rm -r` or `echo "rm -rf x"` don't count. A shell's
    // `-c` script starts one, quoted or not (`sh -c "rm -rf x"`, `bash -lc rm -rf ~`), and so do
    // backticks and `$(`.
    private static let start = #"(^\s*|[;&|(\n`]\s*|\b(sudo|xargs|then|do|exec|env|nohup|command|time|nice)\s+|\bnice\s+-n\s*-?\d+\s+|\btimeout\s+\S+\s+|\s-[a-z]*c\s+["']?)"#
    // `\rm` skips an alias; still rm.
    private static let rmRecursive = start + #"\\?(\S*/)?rm\s+(-{1,2}[a-zA-Z-]+\s+)*(-[a-zA-Z]*[rR][a-zA-Z]*|--recursive)\b"#

    // `git -C repo …` and `git --no-pager …` are still git commands.
    private static let git = #"\bgit(\s+(-[cC]\s+\S+|--[\w-]+(=\S+)?))*\s+"#

    private static let rules: [(pattern: String, reason: String)] = [
        (rmRecursive + #"[^;&|]*\s(\.\.|/|~)"#, "deletes files outside the folder"),
        (rmRecursive, "deletes folders"),
        (git + #"push\b[^;&|]*(\s--force\b|\s-[a-zA-Z]*f[a-zA-Z]*\b|\s--force-with-lease\b|\s\+\S)"#, "force-pushes"),
        (git + #"push\b[^;&|]*\s(--delete\b|-d\s|:\S)"#, "deletes a remote branch"),
        (git + #"reset\s+[^;&|]*--hard\b"#, "throws away local changes"),
        // A dry run (-n) deletes nothing.
        (git + #"clean(?![^;&|]*(\s-[a-zA-Z]*n|\s--dry-run))\s+[^;&|]*-[a-zA-Z]*f"#, "deletes untracked files"),
        (git + #"(checkout|restore)\s+(?!--staged\b|-S\b)([^;&|\s]+\s+)?(--\s+)?\.(\s|$)"#, "throws away local changes"),
        (git + #"branch\s+[^;&|]*-D\b"#, "deletes a branch"),
        (git + #"stash\s+(clear|drop)\b"#, "deletes stashed changes"),
        (start + #"sudo\s"#, "runs as administrator"),
        (#"\b(curl|wget)\b[^;&]*\|\s*(sudo\s+)?((ba|z|da)?sh\b|(python3?|node|perl|ruby)(\s+-)?\s*($|[;&|)]))"#, "runs a downloaded script"),
        (#"\b((ba|z|da)?sh|source|\.|eval)\s+(-\w+\s+)*["']?(\$\(|<\()\s*(curl|wget)\b"#, "runs a downloaded script"),
        (#"\b(mkfs|diskutil\s+(erase|partition)|dd\s+[^;&|]*of=/dev/)"#, "writes to a disk"),
        (#"\bchmod\s+(-R\s+)?([0-7]*777\b|a\+rwx\b)"#, "makes files writable by everyone"),
        (#"\b(aws\s+s3\s+(rm|rb)\b|aws\s+s3\s+sync\b[^;&|]*--delete\b|gsutil\s+(-m\s+)?rm\b)"#, "deletes cloud storage"),
        (#"(?i)\b(drop\s+(table|database|schema)|truncate\s+table)\s+[\w"`\[]"#, "deletes database data"),
        (#"\bfind\b[^;&|]*\s-delete\b"#, "deletes files"),
        // .env.example and friends are templates, not secrets.
        (#"\b(cat|less|more|head|tail|bat|grep|rg|awk|sed|cp|mv|scp|base64|xxd|strings|source|open)\b[^;&|]*((?<![\w-])\.env(\.(?!example|sample|template|dist)\w+)?(\s|$|["'])|\.ssh/(?!known_hosts\b|[\w.-]+\.pub\b)|\.aws/|\.netrc\b|\.npmrc\b|\.pypirc\b|id_(rsa|ed25519|ecdsa)\b(?!\.pub)|\.pem\b|\.p12\b|\.keychain)"#, "reads secrets"),
        (start + #"(printenv|env)\s*($|[;&|>])"#, "prints your environment variables"),
        (#"\b((npm|pnpm|yarn|bun)\s+publish(?![^;&|]*--dry-run)|twine\s+upload|cargo\s+publish|gem\s+push|poetry\s+publish|docker\s+push|gh\s+release\s+create)\b"#, "publishes a package or release"),
        (#"\b(kubectl\s+(apply|delete|replace|rollout|scale|drain)|terraform\s+(apply|destroy)|pulumi\s+(up|destroy)|helm\s+(install|upgrade|uninstall|rollback)|fly(ctl)?\s+deploy|(vercel|netlify)\b[^;&|]*\s--prod)\b"#, "changes live infrastructure"),
        (#"\bcurl\b[^;&|]*(\s(-T|--upload-file)\s|\s(-d|--data|--data-binary|--data-raw|-F|--form)\s+['"]?[\w-]*=?@)"#, "uploads a file"),
        (#"\b(scp|rsync)\b[^;&|]*\s([\w.-]+@)?[\w.-]+:\S*"#, "copies files to another machine"),
    ]

    /// Your own words to treat as risky (Settings → Prompts), matched anywhere in a command, any case.
    public static let customKey = "riskyPatterns"
    static let customPrefix = "matches your rule “"
    public static var custom: [String] {
        (UserDefaults.standard.stringArray(forKey: customKey) ?? []).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Also written for scripts/hook.py, which makes Claude Code ask before any command containing one,
    /// even one it would have run without asking.
    public static func saveCustom(_ words: [String], paths: ClaudePaths = ClaudePaths()) {
        UserDefaults.standard.set(words, forKey: customKey)
        let clean = words.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        try? FileManager.default.createDirectory(at: paths.appDir, withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: clean).write(to: paths.appDir.appendingPathComponent("risky-words.json"), options: .atomic)
    }

    public static func of(command: String, custom: [String] = Risk.custom) -> String? {
        if let r = rules.first(where: { command.range(of: $0.pattern, options: .regularExpression) != nil }) { return r.reason }
        return custom.first { command.localizedCaseInsensitiveContains($0) }.map { "\(customPrefix)\($0)”" }
    }

    /// Temp folders and Claude Code's own plans and memory are where it's expected to write outside the project.
    public static func of(editing path: String, cwd: String) -> String? {
        guard !cwd.isEmpty, !path.isEmpty else { return nil }
        // Through symlinks, from the session's folder, ignoring case (macOS folders are case-insensitive).
        let real = { (p: String) in URL(fileURLWithPath: p).resolvingSymlinksInPath().path.lowercased() }
        let p = real(path.hasPrefix("/") ? path : (cwd as NSString).appendingPathComponent(path)), root = real(cwd)
        let home = real(FileManager.default.homeDirectoryForCurrentUser.path)
        let fine = [root + "/", "/tmp/", "/private/tmp/", "/var/folders/", "/private/var/folders/", home + "/.claude/projects/", home + "/.claude/plans/"]
        return p == root || fine.contains(where: p.hasPrefix) ? nil : "edits a file outside this project"
    }
}

/// `.terminal` makes the hook print nothing, so Claude Code's own prompt decides.
/// Where "Always allow" keeps the rule Claude Code suggested: until the session ends, in the
/// project's .claude/settings.local.json, or in ~/.claude/settings.json.
public enum RuleScope: String, Sendable, CaseIterable {
    case session, project = "localSettings", everywhere = "userSettings"
}

public enum ApprovalAnswer: Equatable, Sendable {
    case allow(always: Bool, scope: RuleScope = .session)
    case deny
    case denyWith(reason: String)
    /// Question text → label; multi-select labels joined with ", ", as the terminal does.
    case answers([String: String])
    case acceptEdits
    /// A plan approved with edits still asked one by one, as the terminal's "manually approve edits".
    case planAskingEdits
    /// Allow, plus the folders Claude Code offered for the rest of the session.
    case allowDirectories
    case terminal

    public var json: Data {
        let o: [String: Any]
        switch self {
        case .allow(let always, let scope): o = ["decision": "allow", "always": always, "scope": scope.rawValue]
        case .deny: o = ["decision": "deny"]
        case .denyWith(let reason): o = ["decision": "deny", "message": reason]
        case .acceptEdits: o = ["decision": "allow", "mode": "acceptEdits"]
        case .planAskingEdits: o = ["decision": "allow", "mode": "default"]
        case .allowDirectories: o = ["decision": "allow", "directories": true]
        case .answers(let a): o = ["answers": a]
        case .terminal: o = [:]
        }
        return (try? JSONSerialization.data(withJSONObject: o, options: .sortedKeys)) ?? Data("{}".utf8)
    }
}

/// One connection per request: the hook sends one line and keeps the connection open until the app
/// answers. End-of-file before that means the hook went away, which `onGone` reports.
/// Only same-user peers are served (getpeereid), and the socket is 0600.
public final class ApprovalServer: @unchecked Sendable {
    public let path: String
    private let onRequest: @Sendable (ApprovalRequest) -> Void
    private let onGone: @Sendable (Int) -> Void
    private let onEvent: @Sendable (AgentEvent) -> Void
    private let queue = DispatchQueue(label: "heydot.approvals")
    private var listener: DispatchSourceRead?
    private var open: [Int: (fd: Int32, source: DispatchSourceRead)] = [:]
    /// Unique across launches, so a notification left from an earlier run can't answer a new prompt.
    private var nextId = Int(Date().timeIntervalSince1970 * 1000)

    private static let maxRequest = 1 << 20

    public init(path: String, onRequest: @escaping @Sendable (ApprovalRequest) -> Void, onGone: @escaping @Sendable (Int) -> Void,
                onEvent: @escaping @Sendable (AgentEvent) -> Void) {
        self.path = path
        self.onRequest = onRequest
        self.onGone = onGone
        self.onEvent = onEvent
    }

    public enum Failure: LocalizedError {
        case socket(String)
        public var errorDescription: String? {
            switch self { case .socket(let why): return "Couldn't listen for approvals: \(why)" }
        }
    }

    public func start() throws {
        try queue.sync {
            guard listener == nil else { return }
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let bytes = Array(path.utf8)
            guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { throw Failure.socket("path too long") }
            withUnsafeMutableBytes(of: &addr.sun_path) { buf in
                buf.copyBytes(from: bytes)
                buf[bytes.count] = 0
            }
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { throw Failure.socket(String(cString: strerror(errno))) }
            unlink(path)
            let ok = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            guard ok == 0, chmod(path, 0o600) == 0, listen(fd, 16) == 0 else {
                let why = String(cString: strerror(errno))
                close(fd)
                unlink(path)
                throw Failure.socket(why)
            }
            let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            src.setEventHandler { [weak self] in self?.accept(fd) }
            src.setCancelHandler { close(fd) }
            src.resume()
            listener = src
        }
    }

    public func stop() {
        queue.sync {
            listener?.cancel()
            listener = nil
            unlink(path)
            for id in Array(open.keys) { reply(id, .terminal) }
        }
    }

    public func answer(_ id: Int, _ a: ApprovalAnswer) {
        queue.async { self.reply(id, a) }
    }

    private func reply(_ id: Int, _ a: ApprovalAnswer) {
        guard let c = open.removeValue(forKey: id) else { return }
        let data = a.json
        _ = data.withUnsafeBytes { write(c.fd, $0.baseAddress, $0.count) }
        c.source.cancel()   // closes fd
    }

    private func accept(_ listenFd: Int32) {
        let fd = Darwin.accept(listenFd, nil, nil)
        guard fd >= 0 else { return }
        var uid: uid_t = 0, gid: gid_t = 0
        var on: Int32 = 1
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else { close(fd); return }
        // An event hook hangs up as soon as it has written its line, and macOS then refuses socket
        // options (EINVAL). The line is already buffered, so it's read without blocking; a prompt
        // whose hook is gone that way has nobody left to answer, so only events are kept.
        let live = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) == 0
            && setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0
        if !live { _ = fcntl(fd, F_SETFL, O_NONBLOCK) }

        var data = Data()
        var buf = [UInt8](repeating: 0, count: 16384)
        while data.count < Self.maxRequest, data.last != UInt8(ascii: "\n") {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            data.append(buf, count: n)
        }
        if let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], o["kind"] as? String == "event" {
            close(fd)
            if let e = AgentEvent.parse(o) { onEvent(e) }
            return
        }
        guard live else { close(fd); return }
        let id = nextId
        nextId += 1
        guard let req = ApprovalRequest.parse(data, id: id) else {
            _ = ApprovalAnswer.terminal.json.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            close(fd)
            return
        }
        // The hook sends nothing more, so anything readable from here on is EOF: it's gone.
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        src.setEventHandler { [weak self] in
            guard let self, self.open.removeValue(forKey: id) != nil else { return }
            src.cancel()
            self.onGone(id)
        }
        src.setCancelHandler { close(fd) }
        open[id] = (fd, src)
        src.resume()
        onRequest(req)
    }
}
