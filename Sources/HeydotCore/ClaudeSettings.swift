import Foundation

public enum ClaudeSettings {
    public static let defaultRetentionDays = 30

    public static func retentionDays(_ paths: ClaudePaths) -> Int {
        guard let data = try? Data(contentsOf: paths.settingsFile),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let n = o["cleanupPeriodDays"] as? NSNumber else { return defaultRetentionDays }
        return n.intValue
    }

    public enum Failure: LocalizedError {
        case unreadable(String)
        public var errorDescription: String? {
            switch self {
            case .unreadable(let why): return "Couldn't update ~/.claude/settings.json: \(why). Nothing was changed."
            }
        }
    }

    public static func setRetentionDays(_ days: Int, _ paths: ClaudePaths) throws {
        precondition(days > 0)
        try set("cleanupPeriodDays", days, paths)
    }

    static func model(_ paths: ClaudePaths) -> String? {
        (try? Data(contentsOf: paths.settingsFile)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["model"] as? String
    }

    static func setModel(_ model: String?, _ paths: ClaudePaths) throws { try set("model", model, paths) }

    static func set(_ key: String, _ value: Any?, _ paths: ClaudePaths) throws {
        let fm = FileManager.default
        let backup = paths.settingsFile.appendingPathExtension("heydot-backup")
        if !fm.fileExists(atPath: backup.path), let data = try? Data(contentsOf: paths.settingsFile) { try data.write(to: backup) }
        // Read as late as possible: Claude Code and other tools write this file too.
        var obj: [String: Any] = [:]
        if fm.fileExists(atPath: paths.settingsFile.path) {
            guard let o = try JSONSerialization.jsonObject(with: Data(contentsOf: paths.settingsFile)) as? [String: Any] else {
                throw Failure.unreadable("it isn't a JSON object")
            }
            obj = o
        }
        let text = (try? String(contentsOf: paths.settingsFile, encoding: .utf8)) ?? ""
        obj[key] = value
        // Your formatting and key order stay: only this key's value changes in the text. If that can't be done safely
        // (or the result reads back differently), the whole file is written out instead.
        let out = try edited(text, key: key, value: value).flatMap { new -> Data? in
            let data = Data(new.utf8)
            guard let back = try? JSONSerialization.jsonObject(with: data) as? NSDictionary, back.isEqual(to: obj) else { return nil }
            return data
        } ?? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        // Through a symlinked settings.json (dotfiles), not over the link.
        try out.write(to: paths.settingsFile.resolvingSymlinksInPath(), options: .atomic)
    }

    /// Sets, adds or removes one top-level key with a plain value, leaving the rest of the text as it was.
    static func edited(_ text: String, key: String, value: Any?) -> String? {
        let chars = Array(text.utf16)
        var rendered: String?
        if let value {
            guard let d = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes]) else { return nil }
            rendered = String(decoding: d, as: UTF8.self)
        }
        // Walk the text once: where the object opens, and where this key's value starts and ends at the top level.
        var depth = 0, i = 0, open: Int?, lastKeyLine: (start: Int, sep: String)?
        var found: (keyStart: Int, valueStart: Int, valueEnd: Int)?
        func skipSpace(_ j: Int) -> Int { var j = j; while j < chars.count, [32, 9, 10, 13].contains(chars[j]) { j += 1 }; return j }
        func stringEnd(_ j: Int) -> Int { var j = j + 1; while j < chars.count, chars[j] != 34 { if chars[j] == 92 { j += 1 }; j += 1 }; return j }
        while i < chars.count {
            switch chars[i] {
            case 34:
                let end = stringEnd(i)
                let colon = skipSpace(end + 1)
                if depth == 1, colon < chars.count, chars[colon] == 58 {
                    let name = String(decoding: chars[(i + 1)..<min(end, chars.count)], as: UTF16.self)
                    lastKeyLine = (i, String(decoding: chars[(end + 1)..<skipSpace(colon + 1)], as: UTF16.self))
                    if name == key {
                        let vs = skipSpace(colon + 1)
                        guard vs < chars.count, chars[vs] != 123, chars[vs] != 91 else { return nil }   // objects and arrays: rewrite
                        var ve = chars[vs] == 34 ? stringEnd(vs) + 1 : vs
                        if chars[vs] != 34 { while ve < chars.count, ![44, 125, 32, 9, 10, 13].contains(chars[ve]) { ve += 1 } }
                        found = (i, vs, ve)
                    }
                    i = colon
                } else { i = end }
            case 123, 91:
                if depth == 0 && chars[i] == 123 { open = i }
                depth += 1
            case 125, 93: depth -= 1
            default: break
            }
            i += 1
        }
        let str = { (a: Int, b: Int) in String(decoding: chars[a..<b], as: UTF16.self) }
        if let f = found {
            if let rendered { return str(0, f.valueStart) + rendered + str(f.valueEnd, chars.count) }
            // Removing: the key's whole line and one comma, before or after it.
            var a = f.keyStart, b = f.valueEnd
            let next = skipSpace(b)
            if next < chars.count, chars[next] == 44 { b = next + 1 } else {
                var c = a - 1
                while c >= 0, [32, 9, 10, 13].contains(chars[c]) { c -= 1 }
                if c >= 0, chars[c] == 44 { a = c }
            }
            while a > 0, [32, 9].contains(chars[a - 1]) { a -= 1 }
            if a > 0, chars[a - 1] == 10, b < chars.count, chars[b] == 10 { b += 1 }
            return str(0, a) + str(b, chars.count)
        }
        guard let rendered else { return text }
        guard let open else { return nil }
        // Added as the first key, with the file's own indent and separator.
        let sep = lastKeyLine?.sep ?? ": "
        var indent = "  "
        if let k = lastKeyLine?.start {
            var a = k
            while a > 0, [32, 9].contains(chars[a - 1]) { a -= 1 }
            indent = str(a, k)
        }
        let rest = skipSpace(open + 1)
        let empty = rest < chars.count && chars[rest] == 125
        return str(0, open + 1) + "\n\(indent)\"\(key)\"\(sep)\(rendered)" + (empty ? "\n" : ",") + str(open + 1, chars.count)
    }
}

/// Lasting "Always allow" rules added from Heydot, so Settings can list them and take them back.
/// Session rules aren't kept: they end with their session.
public struct AllowedRule: Codable, Equatable, Identifiable, Sendable {
    public let rule: String
    public let everywhere: Bool
    public let cwd: String
    public let at: Date
    public var id: String { "\(everywhere ? "" : cwd)|\(rule)" }

    public init(rule: String, everywhere: Bool, cwd: String, at: Date = Date()) {
        self.rule = rule; self.everywhere = everywhere; self.cwd = cwd; self.at = at
    }

    public func settingsFile(_ paths: ClaudePaths) -> URL {
        everywhere ? paths.settingsFile : URL(fileURLWithPath: cwd).appendingPathComponent(".claude/settings.local.json")
    }

    static func logFile(_ paths: ClaudePaths) -> URL { paths.appDir.appendingPathComponent("allowed-rules.json") }

    public static func load(_ paths: ClaudePaths) -> [AllowedRule] {
        (try? Data(contentsOf: logFile(paths))).flatMap { try? JSONDecoder().decode([AllowedRule].self, from: $0) } ?? []
    }

    public static func save(_ rules: [AllowedRule], _ paths: ClaudePaths) {
        try? FileManager.default.createDirectory(at: paths.appDir, withIntermediateDirectories: true)
        try? JSONEncoder().encode(rules).write(to: logFile(paths), options: .atomic)
    }

    /// Takes the rule out of `permissions.allow` in the file Claude Code wrote it to. A rule that's
    /// already gone (removed by hand) counts as removed.
    public func remove(_ paths: ClaudePaths) throws {
        let file = settingsFile(paths)
        guard let data = try? Data(contentsOf: file) else { return }
        guard var o = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ClaudeSettings.Failure.unreadable("it isn't a JSON object")
        }
        var perms = o["permissions"] as? [String: Any] ?? [:]
        // Claude Code stores brackets inside a rule escaped (`print\(2\)`), so compare without them.
        let plain = { (r: String) in r.replacingOccurrences(of: "\\", with: "") }
        let same = { (e: Any) in (e as? String).map(plain) == plain(rule) }
        guard let allow = perms["allow"] as? [Any], allow.contains(where: same) else { return }
        perms["allow"] = allow.filter { !same($0) }
        o["permissions"] = perms
        // Only the rule's own text goes, so the file keeps your formatting; if that reads back wrong, it's written out whole.
        let edited = Self.without(String(decoding: data, as: UTF8.self), where: { plain($0) == plain(rule) }).flatMap { t -> Data? in
            let d = Data(t.utf8)
            guard let back = try? JSONSerialization.jsonObject(with: d) as? NSDictionary, back.isEqual(to: o) else { return nil }
            return d
        }
        try (edited ?? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]))
            .write(to: file.resolvingSymlinksInPath(), options: .atomic)
    }

    /// The text with every string value that matches taken out of its list, along with its comma and line.
    static func without(_ text: String, where match: (String) -> Bool) -> String? {
        var chars = Array(text.utf16)
        func skipSpace(_ j: Int) -> Int { var j = j; while j < chars.count, [32, 9, 10, 13].contains(chars[j]) { j += 1 }; return j }
        var spans: [(Int, Int)] = [], i = 0
        while i < chars.count {
            guard chars[i] == 34 else { i += 1; continue }
            var e = i + 1
            while e < chars.count, chars[e] != 34 { if chars[e] == 92 { e += 1 }; e += 1 }
            guard e < chars.count else { return nil }
            let next = skipSpace(e + 1)
            if next >= chars.count || chars[next] != 58,
               let v = try? JSONSerialization.jsonObject(with: Data(String(decoding: chars[i...e], as: UTF16.self).utf8), options: .fragmentsAllowed) as? String,
               match(v) { spans.append((i, e + 1)) }
            i = e + 1
        }
        guard !spans.isEmpty else { return nil }
        for (start, end) in spans.reversed() {
            var a = start, b = end
            let next = skipSpace(b)
            if next < chars.count, chars[next] == 44 { b = next + 1 } else {
                var c = a - 1
                while c >= 0, [32, 9, 10, 13].contains(chars[c]) { c -= 1 }
                if c >= 0, chars[c] == 44 { a = c }
            }
            while a > 0, [32, 9].contains(chars[a - 1]) { a -= 1 }
            if a > 0, chars[a - 1] == 10, b < chars.count, chars[b] == 10 { b += 1 }
            chars.removeSubrange(a..<b)
        }
        return String(decoding: chars, as: UTF16.self)
    }
}
