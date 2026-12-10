import Foundation

/// Heydot reads files Claude Code never promised to keep the same. This checks each one it depends on,
/// so a Claude Code update that changes a file turns off one feature with a plain message instead of failing quietly.
public enum Compatibility {
    /// The newest Claude Code release this version of Heydot was checked against. Bump it after checking a new one.
    public static let tested = "2.1.335"

    public struct Check: Identifiable, Equatable, Sendable {
        public let id: String
        public let title: String
        /// nil: working. Otherwise what's wrong, in a sentence.
        public let problem: String?
        public var ok: Bool { problem == nil }
    }

    /// `claude --version` prints "2.1.332 (Claude Code)".
    public static func version(_ output: String) -> String? {
        output.split(whereSeparator: \.isWhitespace).first.map(String.init).flatMap { $0.first?.isNumber == true ? $0 : nil }
    }

    /// Only a new minor or major release counts: Claude Code ships patch releases every few days, and the
    /// file checks below catch a patch that breaks something.
    public static func isNewer(_ v: String, than base: String = tested) -> Bool {
        let release = { (s: String) in s.prefix { $0 != "-" }.split(separator: ".").prefix(2).joined(separator: ".") }
        return release(v).compare(release(base), options: .numeric) == .orderedDescending
    }

    public static func checks(_ paths: ClaudePaths) -> [Check] {
        let fm = FileManager.default
        var out: [Check] = []

        let pidFiles = ((try? fm.contentsOfDirectory(at: paths.sessionsDir, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }
        let parsed = pidFiles.filter { (try? Data(contentsOf: $0)).flatMap(LiveSessions.parsePidFile) != nil }
        out.append(Check(id: "sessions", title: "Running sessions",
                         problem: !pidFiles.isEmpty && parsed.isEmpty ? "A Claude Code update hid running sessions. Updating Heydot usually fixes it." : nil))

        let status = try? Data(contentsOf: paths.statusFile)
        let usageProblem: String? = status.map { UsageSnapshot.parse($0, updatedAt: Date()) == nil && !$0.isEmpty
            ? "A Claude Code update took usage numbers out of the status line. The bars are paused." : nil } ?? nil
        out.append(Check(id: "usage", title: "Usage bars", problem: usageProblem))

        let newest = newestTranscript(paths)
        let transcriptProblem: String? = newest.flatMap { url -> String? in
            guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 2048 else { return nil }
            let s = HistoryScanner.parse(url: url, mtime: Date(), size: Int64(size), folderSlug: "")
            return s?.firstAt == nil ? "A Claude Code update changed transcripts. History and conversations may be empty." : nil
        }
        out.append(Check(id: "history", title: "History and conversations", problem: transcriptProblem))
        return out
    }

    static func newestTranscript(_ paths: ClaudePaths) -> URL? {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: paths.projectsDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let recent = dirs.sorted { mtime($0) > mtime($1) }.prefix(5)
        return recent.flatMap { (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] }
            .filter { $0.pathExtension == "jsonl" }.max { mtime($0) < mtime($1) }
    }

    private static func mtime(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast }
}
