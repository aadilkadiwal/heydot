import Foundation

/// "What will this do?" for a risky command, worked out on this Mac without running it: how much a delete
/// would remove and whether git could bring it back, or what a hard reset or clean would throw away.
public enum BlastRadius {
    public static func explain(_ command: String, cwd: String) -> String? {
        for segment in segments(command) {
            let words = tokens(segment)
            // After a cd the folder isn't known for sure, and a wrong "deletes nothing" is worse than no answer.
            if let first = words.first, ["cd", "pushd", "popd"].contains(first) { return nil }
            // rm only as the command itself (after sudo and the like), so `echo rm -rf x` isn't read as a delete.
            let lead = words.prefix { prefixes.contains($0) }
            guard lead.count < words.count, (words[lead.count] as NSString).lastPathComponent == "rm" else {
                if let git = gitEffect(words, cwd: cwd) { return git }
                continue
            }
            let args = Array(words[(lead.count + 1)...])
            let flags = args.prefix { $0 != "--" }.filter { $0.hasPrefix("-") }
            guard flags.contains(where: { !$0.hasPrefix("--") && $0.contains(where: { $0 == "r" || $0 == "R" }) || $0 == "--recursive" })
            else { continue }
            // Everything after `--` is a name, even one starting with a dash.
            let end = args.firstIndex(of: "--")
            let names = (end.map { Array(args[..<$0]) } ?? args).filter { !$0.hasPrefix("-") } + (end.map { Array(args[($0 + 1)...]) } ?? [])
            return deletes(withoutRedirects(names), cwd: cwd)
        }
        return onlyReads(command) ? "Changes no files: it only reads or prints." : nil
    }

    /// "0 KB", never the formatter's "Zero KB".
    public static func size(_ bytes: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowsNonnumericFormatting = false
        return f.string(fromByteCount: bytes)
    }

    // Commands that only read or print. With no redirect or substitution, a line made only of these changes nothing.
    private static let readOnly: Set<String> = ["echo", "printf", "pwd", "ls", "cat", "head", "tail", "wc", "date", "whoami",
                                                "which", "true", "grep", "rg", "find", "stat", "file", "du", "df", "env", "printenv"]

    private static func onlyReads(_ command: String) -> Bool {
        guard !command.contains(where: { ">`".contains($0) }), !command.contains("$("), !command.contains("-delete"),
              !command.contains("-exec") else { return false }
        let segs = segments(command)
        return !segs.isEmpty && segs.allSatisfy { seg in tokens(seg).first.map { readOnly.contains(($0 as NSString).lastPathComponent) } ?? false }
    }

    private static let prefixes: Set<String> = ["sudo", "env", "nohup", "command", "time", "nice", "exec", "xargs"]

    static func deletes(_ targets: [String], cwd: String) -> String? {
        let paths = targets.flatMap { expand($0, cwd: cwd) }
        guard !paths.isEmpty else { return nil }
        let root = normalized(cwd)
        let outside = paths.filter { $0 != root && !$0.hasPrefix(root + "/") }
        let existing = paths.filter { FileManager.default.fileExists(atPath: $0) }
        if existing.isEmpty { return "Nothing there yet, so it deletes nothing right now." }
        var files = 0, bytes: Int64 = 0, capped = false
        for p in existing { count(p, &files, &bytes, &capped) }
        let amount = "\(capped ? "over " : "")\(files.formatted()) \(files == 1 ? "file" : "files") (\(size(bytes)))"
        var parts = ["Deletes \(amount)" + (outside.isEmpty ? " inside this project." : ".")]
        if !outside.isEmpty {
            parts.append("Outside this project: \(outside.prefix(3).map(short).joined(separator: ", ")).")
        }
        let tracked = existing.reduce(0) { $0 + trackedFiles($1, cwd: cwd) }
        parts.append(tracked == 0 ? "None are tracked by git, so git can't bring them back."
                     : "\(tracked.formatted()) \(tracked == 1 ? "is" : "are") tracked by git, so git can bring \(tracked == 1 ? "it" : "those") back.")
        return parts.joined(separator: " ")
    }

    private static func gitEffect(_ w: [String], cwd start: String) -> String? {
        guard var g = w.firstIndex(of: "git") else { return nil }
        var cwd = start
        // Global options before the subcommand: `git -C repo clean -fd` works in repo.
        while g + 1 < w.count, w[g + 1].hasPrefix("-") {
            if ["-C", "-c"].contains(w[g + 1]), g + 2 < w.count {
                if w[g + 1] == "-C" { cwd = expand(w[g + 2], cwd: cwd).first ?? cwd }
                g += 2
            } else { g += 1 }
        }
        guard g + 1 < w.count else { return nil }
        let sub = w[g + 1], rest = Array(w[(g + 2)...])
        if sub == "reset", rest.contains("--hard") {
            let n = changedFiles(cwd)
            return n == 0 ? "No uncommitted changes, so it only moves the branch." : "Throws away uncommitted changes to \(n.formatted()) \(n == 1 ? "file" : "files"). Git can't bring them back."
        }
        if sub == "clean", rest.contains(where: { $0.hasPrefix("-") && $0.contains("f") }) {
            let flag = { (c: Character) in rest.contains { $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains(c) } }
            // -x also deletes ignored files (.env, node_modules); -X only those.
            let n = git(["clean", "-n"] + (flag("d") ? ["-d"] : []) + (flag("x") ? ["-x"] : []) + (flag("X") ? ["-X"] : []), cwd: cwd)?.split(separator: "\n").count ?? 0
            return n == 0 ? "No untracked files, so it deletes nothing right now." : "Deletes \(n.formatted()) untracked \(n == 1 ? "file" : "items"). Git can't bring them back."
        }
        if (sub == "checkout" || sub == "restore"), rest.last == "." {
            // Only edits not yet staged, and only under this folder: that's what "." restores.
            let files = (git(["diff", "--name-only", "--relative", "--", "."], cwd: cwd) ?? "").split(separator: "\n").map(String.init)
            guard !files.isEmpty else { return "No unstaged changes here, so it changes nothing." }
            let named = files.count <= 3 ? files.joined(separator: ", ") : files.prefix(2).joined(separator: ", ") + " and \(files.count - 2) more"
            return "Throws away your unstaged changes to \(named). Git can't bring them back."
        }
        return nil
    }

    private static func changedFiles(_ cwd: String) -> Int {
        (git(["status", "--porcelain", "--untracked-files=no"], cwd: cwd) ?? "").split(separator: "\n").count
    }

    // ponytail: stops counting at 200,000 files so a huge node_modules can't stall the card; says "over" past that.
    private static func count(_ path: String, _ files: inout Int, _ bytes: inout Int64, _ capped: inout Bool) {
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
        guard isDir.boolValue else {
            files += 1
            bytes += Int64((try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value ?? 0)
            return
        }
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: keys) else { return }
        for case let url as URL in e {
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            files += 1
            bytes += Int64(v.fileSize ?? 0)
            if files >= 200_000 { capped = true; return }
        }
    }

    private static func trackedFiles(_ path: String, cwd: String) -> Int {
        (git(["ls-files", "--", path], cwd: cwd) ?? "").split(separator: "\n").count
    }

    private static func git(_ args: [String], cwd: String) -> String? {
        guard let r = try? Subprocess.run(URL(fileURLWithPath: "/usr/bin/git"), ["-C", cwd] + args, timeout: 5), r.status == 0, !r.timedOut else { return nil }
        return String(decoding: r.output, as: UTF8.self)
    }

    /// `~`, relative paths and globs, the way the shell would see them. Variables are left alone (unknown).
    static func expand(_ word: String, cwd: String) -> [String] {
        // Variables, escapes and {a,b} lists aren't worked out here: unknown, rather than wrongly "nothing there".
        guard !word.contains(where: { "$\\{".contains($0) }) else { return [] }
        var w = word
        if w == "~" || w.hasPrefix("~/") { w = FileManager.default.homeDirectoryForCurrentUser.path + w.dropFirst() }
        if !w.hasPrefix("/") { w = (cwd as NSString).appendingPathComponent(w) }
        guard w.contains(where: { "*?[".contains($0) }) else { return [normalized(w)] }
        var g = glob_t()
        defer { globfree(&g) }
        guard glob(w, 0, nil, &g) == 0 else { return [] }
        return (0..<Int(g.gl_matchc)).compactMap { g.gl_pathv[$0].map { normalized(String(cString: $0)) } }
    }

    /// standardizingPath drops "/private" from /private/tmp only when the path exists, so do it always.
    static func normalized(_ p: String) -> String {
        let s = (p as NSString).standardizingPath
        return s.hasPrefix("/private/tmp/") || s.hasPrefix("/private/var/") ? String(s.dropFirst(8)) : s
    }

    private static func short(_ p: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return p == home ? "~" : p.hasPrefix(home + "/") ? "~" + p.dropFirst(home.count) : p
    }

    /// `2> /dev/null`, `>log` and the like name where output goes, not what gets deleted.
    static func withoutRedirects(_ words: [String]) -> [String] {
        var out: [String] = [], skipNext = false
        for w in words {
            if skipNext { skipNext = false; continue }
            if w.range(of: #"^(\d*|&)>>?$|^\d*<$"#, options: .regularExpression) != nil { skipNext = true; continue }
            if w.range(of: #"^(\d*|&)>>?|^\d*<"#, options: .regularExpression) != nil { continue }
            out.append(w)
        }
        return out
    }

    static func segments(_ command: String) -> [String] {
        command.components(separatedBy: CharacterSet(charactersIn: ";&|\n")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func tokens(_ s: String) -> [String] {
        var out: [String] = [], cur = "", quote: Character?, escaped = false
        for c in s {
            // Outside single quotes a backslash keeps the next character as it is (`my\ dir` is one word).
            if escaped { cur.append(c); escaped = false; continue }
            if c == "\\", quote != "'" { escaped = true; continue }
            if let q = quote { if c == q { quote = nil } else { cur.append(c) } }
            else if c == "'" || c == "\"" { quote = c }
            else if c == " " || c == "\t" { if !cur.isEmpty { out.append(cur); cur = "" } }
            else { cur.append(c) }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }
}
