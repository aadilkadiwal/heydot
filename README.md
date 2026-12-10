# Heydot

Dot says hey when a Claude Code session needs you. A macOS menu bar app for your [Claude Code](https://claude.com/claude-code) sessions:

- **Usage at a glance**: Dot, the app's face, opens the menu with one line ("2 working · 1 idle", "Nothing needs you") and slim bars for your 5-hour and weekly limits, with reset times. They're the same numbers `/usage` shows. A bar is grey, turns orange at your warning level and red when it's full, and tells you when you'll run out at your current pace. A thin tick marks how much of the window's time has gone, so you can see at a glance whether you're ahead of pace. In the menu bar, Dot's rim is the same meter, and a number joins it from 50%: "86% · full ~14:48", "100% · back 15:45".
- **Running and Recent**: the menu opens on what's running, newest first. A blue dot means it's working, orange means it needs you. Under each name you see its folder, its branch when it isn't main, and what it's doing ("shop-api · Bash: npm test 1:23"). Context shows once it passes 70%. Recent is one click away, with the last 15 sessions to preview or resume. Search looks through both. ⌘1 and ⌘2 switch. A small chip shows a session's mode when it isn't the default (Accept edits, Plan, Auto, Bypass). After `/clear` both halves keep the same name, so the older one says *before clear* with its first prompt.
- **Answer Claude without switching windows**: permission prompts, questions and plans show up as cards in the menu and in the Waiting tab, and as alerts with buttons. Each card says what the session did since you last looked ("edited 4 files · ran 6 commands"). "For this session" allows the suggested rule until the session ends; its arrow keeps it in this project or in every project, and Settings lists those lasting rules with Remove. When Claude Code offers folder access, **Allow <folder> for this session** answers that too. Several prompts at once show as one card in focus and one-line rows for the rest. In the menu, ⌘⏎ approves the selected card, ⌘⌫ denies it and ⏎ shows it in its terminal. Each card starts with an icon for what it is: a hand for a permission, a speech bubble for a question, a clipboard for a plan, a triangle for a risky command. Risky commands (deleting folders, force-pushing, `sudo`, piping a download into a shell, reading secrets like `.env` or `~/.ssh`, publishing a package, deploying, uploading a file, editing outside the project) are marked in red with the reason, Deny is the main button, and they always need a click. You can add your own words to treat as risky (Settings → General); a card they catch shows the word as you typed it. A risky card also says **what it will do**, worked out without running it: how many files a delete removes and whether git can bring them back, or what a hard reset throws away. The terminal still asks too, and whichever you answer first counts.
- **While you were away**: open the menu after ten minutes or more and a short recap comes first: what each session finished (how long it took, what it changed and its commits), which one waited on you and for how long, and what's still working. Esc or Got it clears it.
- **Looks stuck**: when a session runs the same command and gets the same error three times in a row, its row says so and one alert offers Show, Reply or Ignore (quiet until the error changes).
- **Alerts with Dot**: you hear about it when a session needs you, a long task finishes (with the first line of Claude's reply), or a limit gets close. Alerts drop from the notch, or from Dot in the menu bar on a screen without one, each with its own sound. Settings → Alerts plays a sample of each. A prompt nobody answers gets one reminder after five minutes. In a Focus, only prompts get through, quietly. Right-click Dot to snooze alerts for an hour. When you're away, alerts come as macOS notifications.
- **Reply from the menu**: Reply on a row or on the Done alert types a follow-up into the session's iTerm tab or tmux pane. If it's still working, the reply waits and goes out when it finishes.
- **Claude's status**: when Claude Code or the API is having problems (from status.claude.com), a line in the menu says so, with a link.
- **Keep the Mac awake** while a session works, off by default (Settings, or right-click Dot).
- **Right-click Dot** for Snooze, Keep awake, New session, Details, Settings and Quit.
- **Shortcut**: record your own key to open the menu from any app (Settings → Shortcuts, or the welcome card). It's off until you choose one, and it's the only Heydot key that works outside the app, so it never takes a shortcut you already use.
- **Health**: Settings (⌘,) shows whether the hooks work and repairs them in one click.
- **Phone in one click**: open a running session on the Claude phone app while it keeps running on your Mac, or disconnect the phone again. No restart.
- **Rename** running sessions (types `/rename`) and closed ones.
- **New session without a terminal**: pick a folder and, if you like, a first prompt, then start it for your phone or open it in your terminal. In a git repo it can start in its own worktree, so it can't touch your checkout. When your limit is used up, **Start when the limit resets** queues it: it waits under Queued and starts by itself at the reset, keeping the Mac awake until then if you want.
- **History**: projects in the sidebar, search, the last prompt under each name, branch and time columns, the whole conversation in the side panel, resume in your terminal, delete one or many, clean up empty sessions in one click, and keep history for 1 week, 2 weeks or 30 days.
- **Usage patterns**: a weekday × hour heatmap of when your 5-hour limit goes up, and how often you hit it. **This week** above it: prompts you answered, how long a prompt usually waited, how long Claude sat waiting on you in all, limit hits, the busiest project and when the limit usually runs out.
- **Approvals**: every answer for 30 days in Details → Approvals: what was asked, what you said, where you said it (menu, alert, notification, terminal) and how long it waited. Filter by risky or denied, search, export as CSV.
- **Session timeline**: in a session's Conversation panel, lanes for reading, editing, commands and agents, and orange marks where it waited on you. Click a mark to jump there.
- **Desktop widget**: your limits and what each session is doing, small or medium. Click it to open the menu.
- **Shortcuts and Focus**: Shortcuts actions to get usage, list sessions, start a session in a folder, show a session and open the menu, and a Focus filter that limits alerts to the projects you pick. Answering prompts is deliberately not an action.
- **Test my setup and Report a problem**: Settings → Health sends a harmless test prompt through the real hook and shows each step that worked, checks iTerm's Automation permission and notifications, says which Claude Code version it checked, and pauses only the part a Claude Code update broke. Report a problem collects versions, setup and recent errors (no transcripts, commands or project names) into a GitHub issue you read before sending. Send feedback is in Dot's right-click menu.
- **About**: Settings → About lists everything that leaves your Mac and the CPU time Heydot has used.
- **Increase Contrast**: with the macOS setting on, status colours deepen and tinted cards get a solid edge. VoiceOver reads a new prompt with its command, its risk and how to answer it.
- **Full cleanup**: deleting a session also removes the scratchpad, undo backups and other files Claude Code kept for it, and lets you pick files it created in your project. Undo stays for 30 seconds and waits while you point at it; after that, Details → Recently deleted puts back anything from the last day that's still in the Trash. Settings shows Claude's storage and clears leftovers from sessions that are already gone.

A short tour of the real screens: [`docs/design.html`](docs/design.html). The project page is [`docs/index.html`](docs/index.html).

## Install

```bash
npx heydot
```

Or without Node: `curl -fsSL https://raw.githubusercontent.com/aadilkadiwal/heydot/main/install.sh | bash`, or `./install.sh` from a checkout. Run it again any time to update.

Requirements: macOS 14+, Xcode Command Line Tools (`xcode-select --install`), Claude Code, and iTerm2, Terminal or Ghostty (Settings → General → Open sessions in). Phone, compact, clear, rename and reply type into a running session, which works in iTerm2, and in tmux in any terminal.

The installer:
1. Builds the app from source. Because it's built locally, there's no unsigned download for Gatekeeper to block. The first time, it makes a local signing certificate ("Heydot Local", in its own keychain) so every update keeps the same identity and macOS doesn't ask for folder access again.
2. Copies **Heydot.app** to `/Applications`.
3. Points Claude Code's status line at a small tap script (`~/.claude/heydot/statusline-tap.sh`) that saves the usage numbers and then runs **your original status line unchanged**. Your `settings.json` is backed up first, to `settings.json.heydot-backup`.
4. Runs `scripts/hook.py install`, which adds Heydot's hooks to `~/.claude/settings.json` (prompts, plus background activity hooks that never slow a tool call). Your own hooks are kept as they are.
5. Opens the app. It turns on *Open at login*, which you can switch off in Settings.

## Remove

```bash
npx heydot uninstall    # or ./uninstall.sh from a checkout
```

Restores your original status line, removes the prompt hooks, and removes the app and its data. Your Claude Code sessions are not touched.

## How it works

Heydot has no server and no login. It reads what Claude Code already writes, and every action is a normal `claude` command.

| Shows / does | Source |
|---|---|
| Running sessions, busy/idle, phone on/off | `~/.claude/sessions/<pid>.json` (watched for changes) + `claude agents --json` when that folder changes, while a window is open, or every minute while a background session runs |
| Usage bars | `rate_limits` from the status line JSON, saved by the tap to `~/.claude/heydot/status.json`. A reading counts as new as the last reply on this Mac, since idle sessions keep rewriting it. When none came in the last 5 minutes, Anthropic's usage endpoint fills in (at most every 10 minutes, every 30 with the screen off), and right after a limit resets, so use on your phone or the web shows up. A reading over 15 minutes old is faded with a note that it may be higher. |
| History, names, models, sizes | Head and tail of `~/.claude/projects/*/*.jsonl` (cached) |
| 📱 on a running session (iTerm) | Types `/remote-control` into that exact tab, found by its tty, the same as typing it yourself. It keeps running on the Mac **and** is on your phone. Clicking again chooses *Disconnect* from that menu, so it leaves the phone but keeps running. Works while it's working or running agents too (`/remote-control` runs at once, like in the terminal); not while it's asking you something. If you've typed something in its prompt, nothing is sent and your text is left as it was. |
| 📱 on a background session | It has no window, so it reopens in iTerm with `claude --resume <id> --remote-control`: on your Mac and your phone. |
| Stop | `claude stop <id>` (background) or SIGTERM (terminal). Also removes it from the phone. |
| New for phone | `claude --bg --remote-control -n <name>` in the chosen folder |
| Open / resume a session | Through the terminal's AppleScript: a new tab in iTerm or Ghostty (a new window if none is open), a new window in Terminal. macOS asks once to allow it. |
| Reply | Types your text into the session's iTerm tab (or tmux pane, with `tmux send-keys`) and presses Return, with the same checks as rename: never into a half-typed draft or an open question. A working session gets it when it's idle again. |
| tmux | A session whose tty is a tmux pane is typed into with `send-keys -l` and read with `capture-pane`, so the typing features work in any terminal running tmux. |
| While you were away | Busy-to-idle changes, the activity hooks' counts, waits and `git rev-list --count --since` in each finished session's folder. |
| Looks stuck | The last 1 MB of each working session's transcript, every 20 s: the same Bash command failing (`is_error`) with the same error line three times running, within 15 minutes. Numbers in the error don't count, so timings don't hide a repeat. |
| What will this do? | For `rm -r`: the targets expanded like the shell would (`~`, relative paths, globs), files counted and sized, `git ls-files` for what git can restore. For `git reset --hard`, `git clean` and `git checkout -- .`: `git status` and `git clean -n`. Nothing is run. |
| Approvals log | `~/.claude/heydot/activity.jsonl`, one line per answer or wait, 30 days. |
| Queued starts | Kept in Heydot's settings; started with the same command as New session once the limit's reset has passed. |
| Widget | The app writes `~/.claude/heydot/widget.json` when something changes and asks WidgetKit to redraw. The sandboxed widget reads only that file. |
| Shortcuts and Focus filter | App Intents. Their metadata (`Resources/Metadata.appintents`) is regenerated by `scripts/build-app.sh` when Xcode is installed and committed, so a build with only the Command Line Tools has it too. |
| Compatibility | Health parses a session file, the status line JSON and the newest transcript, and compares `claude --version` with the version this build was checked against. |
| Start in a worktree | Adds `-w <name>` to the command, so Claude Code makes a git worktree and branch for the session. |
| Claude's status | Reads `status.claude.com/api/v2/summary.json` every few minutes while a session works or the menu is open. Only the Claude Code and Claude API parts count. Off in Settings → General. |
| Keep history for 7 / 14 / 30 days | `cleanupPeriodDays` in `~/.claude/settings.json` (Claude Code's own cleanup) |
| Pace forecast | Usage readings logged to `~/.claude/heydot/usage-log.jsonl` (8 days kept). Rate over the last hour (5-hour limit) or day (weekly). |
| Waiting / finished alerts | `waitingFor` and `status` in each session's pid file, read every 3 s (no process started); every 9 s on battery or in Low Power Mode, every 15 s with nothing running or the screen off |
| Context bar | `context_window.used_percentage` from the status line JSON, saved per session by the tap to `~/.claude/heydot/context/<id>.json`. Updates when Claude Code refreshes the status line. |
| Compact context | Types `/compact` into the session (idle only; same safety rules as the phone button). The session keeps its id; its context bar updates when Claude Code finishes the summary. |
| Clear context | Types `/clear` into the session (idle only; same safety rules as the phone button). It starts fresh in the same window; the old conversation stays in Recent, and *Undo* types `/resume <old id>` to bring it back. |
| Rename | Running: types `/rename <name>` (same safety rules as the phone button). Closed: appends a `custom-title` line, as Claude Code does. |
| Answering prompts | Claude Code runs `hook.py` when it's about to ask (`PermissionRequest`) or about to show a question or plan (`PreToolUse`). The hook sends the request over a Unix socket (`~/.claude/heydot/approvals.sock`, owner-only, peer uid checked) and waits up to ~10 min for a permission prompt, 2 min for a question or plan (the card counts down; its terminal button hands it back at once). Your answer is printed in Claude Code's own hook format: allow / deny, the rule Claude Code suggested for *Always allow* or the folders it offered (`addDirectories`), `updatedInput` with your answers for questions. If the app isn't running, approvals are off, or there's no answer, the hook prints nothing and Claude Code asks as usual. Claude Code keeps its prompt on screen meanwhile; when you answer there, the session's pid file stops saying it's waiting and the card goes away. |
| Auto-accept edits | Approving a plan this way switches that session to *accept edits* at its next file-edit prompt (a `setMode` permission update), the same as choosing it in the terminal. |
| Activity line | `PreToolUse` / `PostToolUse` / `SubagentStart` / `SubagentStop` / `Stop` hooks with `async: true`, so they run in the background. Git branch is read from the folder's `.git/HEAD`. |
| Show its window | iTerm and Terminal: the exact tab, by tty. tmux: the pane, then the terminal tab its client is in. kitty and WezTerm: the pane in that folder. Others: the app. |
| Health | `hook.py check` (bundled in the app); *Repair setup* runs `hook.py install`. |
| Risky commands | Pattern checks on the shell command (`Risk` in `Approvals.swift`): recursive `rm`, force push, `git reset --hard` / `clean -f`, `sudo`, `curl … \| sh`, disk tools, `chmod 777`, `DROP TABLE`, `find -delete`, reading secrets, `printenv`, publishing packages, deploy tools, file uploads, copying to another machine, plus your own words. Your own words also get a `PreToolUse` check on every shell command: it answers `ask`, so Claude Code prompts even for a command it would have run on its own; in auto and bypass modes, which settle an `ask` without a prompt, Heydot asks you first (Claude Code's prompt takes over if there's no answer in 2 min). File edits outside the session's folder (temp folders and Claude's own plans and memory excepted). A heuristic: a command it doesn't flag isn't proven safe. |
| Open the menu shortcut | A Carbon hotkey, off until you record one in Settings → Shortcuts, that clicks Heydot's own menu bar item. No Accessibility permission needed. It needs two of ⌃⌥⌘ (or ⌘⇧, or one with an F key), so it can't take ⌃C from your terminal, and Settings turns down combinations macOS already uses. If another app registered the same keys, both respond. |
| Conversation, branch, duration | Read from the transcript: user and assistant lines (subagent lines left out), `gitBranch`, and the first and last message `timestamp`. |
| Usage heatmap | The usage log's 5-hour readings: each rise is added to its weekday and hour. |
| Check for updates | `git fetch` in the folder the installer built from; Update pulls and re-runs `install.sh` |
| Delete / Clean up | Moves the transcript and everything Claude Code keeps for that session to the Trash, so you can still restore them: side folder, scratchpad (`/private/tmp/claude-<uid>/<project>/<id>`), undo backups (`file-history`), `session-env`, debug log, todos, tasks |
| Files a session created | Read from the transcript's Write results (`"type":"create"`). Shown when you delete one session, none ticked. Files in git can't be ticked; files changed after the session are flagged. Files made by shell commands aren't listed. |
| Claude storage / leftovers | Settings shows sizes of conversations, scratchpads and undo backups, and finds per-session data whose transcript is gone (unused for over a day). Clean up by hand or once a day automatically. |

Notes:
- Anthropic allows about one usage check per 10 minutes per login, so use on another device can take up to 10 minutes to show. The dropdown says when the numbers are older than 15 minutes.
- Background sessions only start in folders you've trusted. If a folder isn't trusted yet, the app offers to open it in iTerm so you can accept the prompt.
- Prompts: switch *Answer Claude's prompts from Heydot* off in Settings and Claude Code asks only in the terminal (the hooks stay installed and do nothing). Questions are answered in the dropdown; their notification only shows the question.
- Deleting history frees space on your Mac. Sessions listed on claude.ai or in the phone app are kept on Anthropic's servers and aren't affected.

## Develop

```bash
swift build                      # debug build
scripts/build-app.sh             # -> build/Heydot.app, with the widget inside
```

Nothing in Heydot calls a model or spends money.

Layout:
- `Sources/HeydotCore`: file parsing, `claude` commands, settings. No UI.
- `Sources/Heydot`: SwiftUI menu bar app (`MenuView` dropdown, `DetailsView` window, `Intents` for Shortcuts).
- `Widget`: the desktop widget, packaged as an app extension by `scripts/build-app.sh`.
- `scripts/statusline-tap.sh`: the status line tap.
- `scripts/hook.py`: the Claude Code hook, and its install / uninstall / check (Python 3.9 standard library, what ships with macOS).

## License

MIT, see [LICENSE](LICENSE).
