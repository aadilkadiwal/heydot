import Foundation

/// Whether Claude Code trusts a folder: its "Do you trust the files in this folder?" was accepted there, or in a folder
/// above it inside the same repo. A trusted folder above the repo doesn't count: Claude Code still asks (seen with
/// ~/Projects trusted and ~/Projects/new-repo not). A worktree or a phone start can't answer that question, so they
/// fail in a folder never opened before.
public enum Trust {
    /// nil when ~/.claude.json can't be read: unknown, so nothing is held back.
    public static func isTrusted(_ folder: String) -> Bool? {
        guard let data = try? Data(contentsOf: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json")),
              let projects = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["projects"] as? [String: Any] else { return nil }
        var path = (folder as NSString).standardizingPath
        while true {
            if (projects[path] as? [String: Any])?["hasTrustDialogAccepted"] as? Bool == true { return true }
            if FileManager.default.fileExists(atPath: path + "/.git") { return false }
            let parent = (path as NSString).deletingLastPathComponent
            if parent == path || parent.isEmpty { return false }
            path = parent
        }
    }
}
