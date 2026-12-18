import AppKit
import Foundation

/// Where new and resumed sessions open. Typing into a running session (phone, compact, rename,
/// reply) still needs iTerm, since only iTerm lets Heydot find a tab by tty and type into it.
public enum TerminalApp: String, CaseIterable, Identifiable, Sendable {
    case iterm, terminal, ghostty
    public static let key = "terminalApp"
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .iterm: "iTerm"
        case .terminal: "Terminal"
        case .ghostty: "Ghostty"
        }
    }

    var bundleId: String {
        switch self {
        case .iterm: SessionWindow.itermBundleId
        case .terminal: Terminals.terminalBundleId
        case .ghostty: "com.mitchellh.ghostty"
        }
    }

    public var isInstalled: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) != nil }

    public static var current: TerminalApp { TerminalApp(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .iterm }

    /// A new tab (iTerm, Ghostty) or window (Terminal) running `line` in the user's own shell,
    /// so the shell stays when Claude exits. In iTerm it joins the window already holding one of `near`
    /// (the project's other sessions), else gets its own window rather than whichever one is in front.
    func script(_ line: String, near ttys: [String] = []) -> String {
        let l = ClaudeCLI.appleScriptEscape(line)
        switch self {
        case .iterm:
            let list = ttys.map { "\"\(ClaudeCLI.appleScriptEscape($0))\"" }.joined(separator: ", ")
            return """
            tell application "iTerm"
                activate
                set w to missing value
                set near to {\(list)}
                repeat with aw in windows
                    repeat with t in tabs of aw
                        repeat with s in sessions of t
                            if near contains (tty of s) then set w to aw
                        end repeat
                    end repeat
                end repeat
                if w is missing value then
                    set w to (create window with default profile)
                else
                    select w
                    tell w to create tab with default profile
                end if
                tell current session of w to write text "\(l)"
            end tell
            """
        case .terminal:
            // Launching Terminal opens its own window, so a cold start types into that one instead of adding a second.
            return """
            set wasRunning to application "Terminal" is running
            tell application "Terminal"
                activate
                if not wasRunning then
                    repeat 20 times
                        if (count of windows) > 0 then exit repeat
                        delay 0.1
                    end repeat
                end if
                if wasRunning or (count of windows) is 0 then
                    do script "\(l)"
                else
                    do script "\(l)" in window 1
                end if
            end tell
            """
        case .ghostty:
            return """
            tell application "Ghostty"
                set cfg to new surface configuration
                set initial input of cfg to "\(l)" & linefeed
                if (count of windows) > 0 then
                    new tab in front window with configuration cfg
                else
                    new window with configuration cfg
                end if
                activate
            end tell
            """
        }
    }
}

/// Brings a session's own tab to the front: iTerm and Terminal by tty, a tmux pane (then the
/// terminal tab its client is in), kitty and WezTerm by folder. Any other app is just activated.
enum Terminals {
    static let terminalBundleId = "com.apple.Terminal"

    @MainActor
    static func focus(pid: Int32, cwd: String) async -> Bool {
        let tty = SessionWindow.tty(of: pid)
        let tmux = await Task.detached { tty.flatMap { selectTmuxPane(tty: $0) } }.value
        return focus(pid: pid, tty: tty, tmux: tmux, cwd: cwd)
    }

    @MainActor
    private static func focus(pid: Int32, tty: String?, tmux: (tty: String, pid: Int32)?, cwd: String) -> Bool {
        // Under tmux the session's parents lead to the tmux server, not to a terminal app.
        let (tty, hostPid) = tmux.map { ($0.tty, $0.pid) } ?? (tty, pid)
        guard let app = ClaudeCLI.owningApp(pid: hostPid) else { return false }
        switch app.bundleIdentifier {
        case SessionWindow.itermBundleId:
            if let tty, (try? SessionWindow(tty: tty).focus()) != nil { return true }
        case terminalBundleId:
            if let tty, focusTerminalTab(tty: tty) { return true }
        // Fire and forget: the pane switch doesn't need to finish before the app comes forward.
        case "net.kovidgoyal.kitty":
            DispatchQueue.global().async { _ = run("kitty", ["@", "focus-window", "--match", "cwd:\(cwd)"], extra: ["/Applications/kitty.app/Contents/MacOS/kitty"]) }
        case "com.github.wez.wezterm":
            DispatchQueue.global().async { focusWezTermPane(cwd: cwd) }
        default: break
        }
        return app.activate()
    }

    @MainActor
    private static func focusTerminalTab(tty: String) -> Bool {
        let source = """
        tell application "Terminal"
            repeat with w in windows
                repeat with t from 1 to count of tabs of w
                    if tty of tab t of w is "\(ClaudeCLI.appleScriptEscape(tty))" then
                        set selected tab of w to tab t of w
                        set index of w to 1
                        activate
                        return "ok"
                    end if
                end repeat
            end repeat
        end tell
        """
        var error: NSDictionary?
        return NSAppleScript(source: source)?.executeAndReturnError(&error).stringValue == "ok"
    }

    private static func selectTmuxPane(tty: String) -> (tty: String, pid: Int32)? {
        guard let panes = run("tmux", ["list-panes", "-a", "-F", "#{pane_tty}\t#{session_name}\t#{window_id}\t#{pane_id}"]),
              let pane = rows(panes, 4).first(where: { $0[0] == tty }) else { return nil }
        _ = run("tmux", ["select-window", "-t", pane[2]])
        _ = run("tmux", ["select-pane", "-t", pane[3]])
        guard let clients = run("tmux", ["list-clients", "-F", "#{client_tty}\t#{client_pid}\t#{client_session}"]),
              let client = rows(clients, 3).first(where: { $0[2] == pane[1] }), let pid = Int32(client[1]) else { return nil }
        return (client[0], pid)
    }

    private static func focusWezTermPane(cwd: String) {
        guard let out = run("wezterm", ["cli", "list", "--format", "json"], extra: ["/Applications/WezTerm.app/Contents/MacOS/wezterm"]),
              let panes = try? JSONSerialization.jsonObject(with: Data(out.utf8)) as? [[String: Any]],
              let pane = panes.first(where: { (($0["cwd"] as? String).flatMap { URL(string: $0)?.path }) == cwd }),
              let id = pane["pane_id"] as? Int else { return }
        _ = run("wezterm", ["cli", "activate-pane", "--pane-id", "\(id)"], extra: ["/Applications/WezTerm.app/Contents/MacOS/wezterm"])
    }

    // Tab-separated: a tmux session name can have spaces.
    private static func rows(_ text: String, _ count: Int) -> [[String]] {
        text.split(separator: "\n").map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }.filter { $0.count == count }
    }

    /// GUI apps get a bare PATH, so look in the usual install folders.
    private static func run(_ tool: String, _ args: [String], extra: [String] = []) -> String? {
        let candidates = ["/opt/homebrew/bin/\(tool)", "/usr/local/bin/\(tool)", "/usr/bin/\(tool)"] + extra
        guard let exe = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else { return nil }
        guard let r = try? Subprocess.run(URL(fileURLWithPath: exe), args, timeout: 3), !r.timedOut, r.status == 0 else { return nil }
        return String(decoding: r.output, as: UTF8.self)
    }
}
