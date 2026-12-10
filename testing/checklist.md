# Heydot end-to-end test checklist

Run every case before a release, and the affected sections after any change. Test on real Claude Code
sessions, not renders: a case passes only when the result shows in the terminal, the transcript,
`~/.claude/settings.json` or Heydot's own files, as the case says.

Each case is `ID · steps → expected`. **[M]** means it needs a person's hands (keyboard focus in
Heydot's own windows, real clicks, VoiceOver, sound); everything else can be scripted. **[R]** marks a
regression check for a bug already fixed once.

## Before a pass

1. Note `claude --version`. Every case below is checked against it; record it in the results.
2. Back up `~/.claude/settings.json`, `~/.claude/heydot/activity.jsonl`, `~/.claude/heydot/usage-log.jsonl`
   and `defaults export com.aadilkadiwal.heydot`.
3. Make a throwaway git repo (the **test project**) and run test sessions only there. Never act on, type
   into or stop any other session.
4. Testing a build that isn't installed: quit `/Applications/Heydot.app`, build with `scripts/build-app.sh`,
   start it with `open build/Heydot.app`, and run `scripts/hook.py install` from the same checkout.
5. If a script drives the menu, add a temporary guard so Heydot only acts on sessions whose folder is the
   test project, and remove it after.
6. Pick a test risky word and never type it whole in your own commands (build it as `"qa-""zeta"`), or
   your own session gets caught by it.
7. Scripted keystrokes go to whatever app is in front. If someone is using the Mac, don't send any.
8. Scripted typing isn't user input: after 2 minutes Heydot treats you as away and switches to
   notifications. Post a mouse-move event before each case that expects a notch alert.

## After a pass

- Restore the backups from step 2, remove the test risky word and any test defaults.
- Remove the test sessions' transcripts (`~/.claude/projects/*<test project>*`), new `~/.claude/plans/*.md`
  files, and test lines in `activity.jsonl` and `usage-log.jsonl` (faked readings skew the forecast).
- Quit the test build, relaunch `/Applications/Heydot.app`, and check Settings → Health is all green.
- Fill in the results table at the end.

---

## 1. Install, update, remove

| ID | Case | Expected |
|---|---|---|
| I1 | Fresh install on a Mac without Heydot (`npx heydot`, and `curl … \| bash`) | App in /Applications, opens, Open at login on, Health green |
| I2 | Install with your own hooks, status line and theme already in settings.json | All kept; Heydot's hooks added; backup `settings.json.heydot-backup` written |
| I3 | Run the installer twice | Idempotent: no duplicate hooks (count `heydot/hook.py` refs) |
| I4 | settings.json is invalid JSON | Installer stops with a clear message, exit 1, file untouched |
| I5 | No Xcode Command Line Tools | Clear message; the install window opens |
| I6 | Settings → Check for updates when up to date / when behind | "Up to date." / Update pulls, rebuilds, relaunches |
| I7 | Uninstall | Original status line back, our hooks gone, your hooks kept, app and data removed, sessions untouched |
| I8 | Uninstall when settings.json had only our hooks | File left valid (or removed if it came empty); symlinked file keeps its link |
| I9 | Claude Code not installed | Blocking banner "Can't find Claude Code…" |

## 2. Hooks and Health

| ID | Case | Expected |
|---|---|---|
| H1 | Settings → Health with everything fine | Hooks ok, status line ok, notifications, iTerm Automation, Claude Code version "· checked" |
| H2 | Remove Heydot's hooks by hand → Repair setup | Hooks back; banner "Fixed." |
| H3 | Test my setup | Test prompt goes through the real hook; each step ticks |
| H4 [R] | Claude Code one patch release newer than `Compatibility.tested` | Version shown as checked, no warning (round 3: warned on every patch) |
| H5 | Claude Code one minor release newer | Version in warning colour "newer than this Heydot was checked with" |
| H6 | Delete `~/.claude/heydot/hook.py` while sessions run | Claude Code tools still run (hook command is a no-op), Health says missing |
| H7 | Report a problem | Report shows inline with the privacy line; no transcripts, commands or project names |
| H8 | Settings → About | Lists what leaves the Mac and Heydot's CPU time |

## 3. Usage and limits

| ID | Case | Expected |
|---|---|---|
| U1 | Normal use | Bars match `/usage`; reset times right; time-gone tick in place |
| U2 | Cross the warning level (default 80%) | Bar orange; one "close to the limit" alert with pace estimate; not repeated in the same window |
| U3 | Reach 100% | Bar red; "Limit reached" alert with reset time; menu bar "100% · back hh:mm" |
| U4 | Window resets | Bars drop; queued sessions start; "Your limit reset" alert when sessions were continued |
| U5 | No reading for 15+ min | Bar faded with the "may be higher" note |
| U6 | Change the warning level in Settings | Alerts and bar colour follow the new level |
| U7 | Pace forecast | "full ~hh:mm" only while usage is rising; gone when safe until reset |
| U8 | Usage patterns in Details | Heatmap and This week filled; no crash with an empty log |
| U9 | Switch to Sonnet from a limit alert | Model switches for that session only; your default model in settings.json unchanged |

## 4. Session list (menu)

| ID | Case | Expected |
|---|---|---|
| L1 | Start, work, idle, end a session | Row appears, blue while working, idle grey, gone when it ends |
| L2 | A session waits on a prompt or dialog | Orange dot, "Needs you: …" line |
| L3 | Folder, branch, activity line | "project · branch" (no branch on main); live "Bash: npm test 1:23" |
| L4 [R] | Worktree session | Row shows the project name and the branch, not only the branch (round 3) |
| L5 | Mode chip | Accept edits, Plan, Auto, Bypass shown; none for default |
| L6 | Context bar | Appears above 70% |
| L7 | Recent | Last 15 sessions; preview; resume opens a terminal tab |
| L8 | Search (⌘F) across running and recent; filters working/idle | Right rows; Esc clears |
| L9 | After `/clear` | Both halves named the same; older says "before clear" |
| L10 | Many sessions (10+) | Menu scrolls; no layout break |
| L11 [M] | Keyboard: ⌘1/⌘2, arrows, ⏎, Esc layers | Each does what Settings → Shortcuts lists |

## 5. Permission prompts

| ID | Case | Expected |
|---|---|---|
| P1 | Claude asks to run a command | Card in menu and Waiting tab, notch alert in ~5 s; Allow runs it; logged "Allowed" |
| P2 | Deny | Claude gets "Denied from Heydot"; logged |
| P3 [M] | Deny… with a reason | Claude receives the typed reason |
| P4 | For this session / this project / every project | Rule added to the right place (session, `.claude/settings.local.json`, `~/.claude/settings.json`); listed in Settings with Remove |
| P5 | Remove a lasting rule in Settings | Gone from the settings file |
| P6 | Folder access offered | "Allow <folder> for this session" answers it |
| P7 | Answer in the terminal instead | Card disappears within seconds; logged "Answered in the terminal" |
| P8 | Several prompts at once | One card in focus, rows for the rest; each answers its own session |
| P9 [M] | ⌘⏎ approves, ⌘⌫ denies, ⏎ shows the terminal | As listed |
| P10 | Prompt with a long, multi-line or Unicode command | Card wraps; "Show all n lines" works |
| P11 | Edit outside the project folder | Marked risky "edits a file outside this project" |
| P12 | Unanswered for 5 min | One reminder alert |
| P13 | Heydot quit while Claude asks | Hook returns at once; terminal dialog shows; nothing hangs |
| P14 | Answer prompts switched off | Terminal dialog only; logged as a wait |

## 6. Risky commands

| ID | Case | Expected |
|---|---|---|
| K1 | Each built-in pattern (rm -r, force push, reset --hard, clean -f, sudo, curl\|sh, chmod 777, DROP TABLE, find -delete, .env/.ssh reads, printenv, publish, deploy, upload, scp/rsync) | Red card with the reason; Deny is main; no always-allow; shortcuts can't allow |
| K2 | Safe look-alikes (`git clean -n`, `.env.example`, `git push` without force) | Not flagged |
| K3 | What will this do? for `rm -r` | Files counted and sized, git-restorable split; nothing run |
| K4 | What will this do? for reset --hard / clean / checkout -- . | Lists what would be lost |
| K5 | Add your own risky word; Claude asks for a command containing it | "Risky · your rule", "Contains “word”…" |
| K6 [R] | Own word, default mode, a command Claude Code would run without asking (`echo word`) | Claude Code asks anyway ("Hook PreToolUse:Bash requires confirmation"); Heydot card shows (round 3: ran unasked) |
| K7 [R] | Own word, same command, in auto mode | Hook holds the command; Heydot card with countdown; Allow once runs it, Deny blocks it with the reason |
| K8 | K7 with no answer for 2 min | Claude Code's own prompt takes over and waits |
| K9 | K7 with Heydot quit | Claude Code's own prompt shows at once |
| K10 | Remove the word | Commands run as before (`~/.claude/heydot/risky-words.json` updated) |

## 7. Questions and plans

| ID | Case | Expected |
|---|---|---|
| Q1 | Single question | Card with options; answer reaches Claude |
| Q2 | Two questions, one multi-select | Both answers reach Claude; log lists them in question order (R: was dictionary order) |
| Q3 | "Other" / typed answer [M] | Text reaches Claude |
| Q4 [R] | Card countdown | "m:ss" shown, orange in the last 15 s (round 3: vanished with no warning) |
| Q5 [R] | Press the terminal button on a question or plan | Claude Code's own dialog shows at once |
| Q6 | No answer in 2 min | Dialog moves to the terminal intact; card gone |
| Q7 | Plan: Approve plan | Claude proceeds |
| Q8 [M] | Plan: Approve, auto-accept edits | Session switches to accept edits at its next edit |
| Q9 | Plan: answer in terminal ("Tell Claude what to change") | Card gone |

## 8. Alerts

| ID | Case | Expected |
|---|---|---|
| A1 | Placement automatic on a notched screen / a screen without a notch | From the notch / under Dot |
| A2 | Placement "Under menu bar icon" / "As macOS notifications" | Right place; notifications mode: no notch alert, card waits in the menu |
| A3 | Alert previews in Settings → Alerts | Each kind shows with its sound |
| A4 | Long task finishes (>1 min) | Done alert with first line of the reply, Reply… and Show |
| A5 [R] | Session waiting on you, then its window closed or Claude quit | "Needs you" alert clears within ~10 s; nothing parked in Notification Center (round 3) |
| A6 | Click away an unanswered prompt alert | Moves to Notification Center |
| A7 | Away for 2+ min | Alerts come as macOS notifications instead |
| A8 | Focus on | Only prompts, quietly; Focus filter limits by project |
| A9 | Snooze for an hour (right-click Dot) | No alerts until it ends |
| A10 | Each alert kind switched off in Settings | That kind stops |
| A11 [M] | Notification banners and their buttons (Allow, Deny, Approve plan, Switch to Sonnet) | Visible and working |
| A12 | Looks stuck (same failing command 3×) | Row says so; one alert with Show, Reply, Ignore |

## 9. Acting on sessions

| ID | Case | Expected |
|---|---|---|
| S1 | Stop an idle session | Stops at once |
| S2 | Stop a working, phone or waiting session | Confirm row first; Stop ends it |
| S3 [R][M] | ⌘. then Return on a working session | Return confirms the stop (round 3: needed the mouse) |
| S4 | Stop all idle | Confirm; all idle stop |
| S5 | Phone on / off for an iTerm session | `/remote-control` typed; phone shows it; off disconnects, keeps running |
| S6 | Phone with a half-typed draft or an open question | Nothing typed; banner says why |
| S7 | Rename running / closed | `/rename` typed / custom-title line written |
| S8 | Compact / Clear (+ Undo) | `/compact` / `/clear` typed; Undo resumes the old conversation |
| S9 [M] | Reply from a row or the Done alert | Text typed and sent; queued if working |
| S10 | tmux session | Typing features work via send-keys |
| S11 | Show its window (iTerm, Terminal, Ghostty, tmux) | Right tab or pane comes forward |
| S12 | Background session: phone button | Reopens in iTerm with remote control |

## 10. New session

| ID | Case | Expected |
|---|---|---|
| N1 | Folder, name, first prompt, open in terminal | New tab runs `claude -n name "prompt"` in the folder |
| N2 | Start for phone | Background session with remote control; prompt runs |
| N3 [R] | Worktree toggle | Preview says "Branch worktree-<name> in <project>/.claude/worktrees"; the session really runs there and the worktree goes on exit (round 3: preview showed the wrong folder) |
| N4 | Untrusted folder for a phone start | Offers to open it in iTerm to accept trust |
| N5 | Start when the limit resets | Queued; starts by itself after the reset |
| N6 | Other folder… picker | Picked folder used |

## 11. Details window

| ID | Case | Expected |
|---|---|---|
| D1 [R][M] | View details… while Details is already open behind another app | Details comes to the front (round 3: may stay behind) |
| D2 [M] | Sidebar projects, search, columns, side panel conversation | Correct project names (worktrees under their project); conversation readable |
| D3 [M] | Session timeline | Lanes filled; waiting marks jump to their place |
| D4 | Delete one session (⌘K → Delete…) | Moved to Trash with its side files; Undo banner restores |
| D5 | Files a session created | Listed, none ticked; git files can't be ticked |
| D6 | Recently deleted | Restores anything from the last day still in the Trash |
| D7 | Clean up empty sessions; retention 7/14/30 days | Done; `cleanupPeriodDays` written |
| D8 | Approvals tab | Every answer with where and how long; risky/denied filters; CSV export opens |
| D9 [M] | Delete key, keyboard navigation in lists | Works with focus in Details |

## 12. Settings

| ID | Case | Expected |
|---|---|---|
| G1 | Every toggle on General, Alerts, Prompts, Shortcuts | Takes effect without restart and survives relaunch |
| G2 [M] | Record a menu shortcut; record one macOS already uses | Works from any app / turned down with a message |
| G3 | Open sessions in iTerm / Terminal / Ghostty | Open, resume and show use that app |
| G4 | Claude storage and leftovers | Sizes shown; Clean up moves to Trash |
| G5 | Keep Mac awake while working | Assertion held only while a session works |
| G6 | Open at login off/on | Login item follows |

## 13. Widget, Shortcuts, accessibility

| ID | Case | Expected |
|---|---|---|
| W1 | Add the widget (small, medium) | Limits and sessions; updates on changes; click opens the menu |
| W2 [M] | Shortcuts actions: usage, list sessions, start session, show session, open menu | Each runs; no action answers prompts |
| W3 [M] | VoiceOver on a new prompt | Reads the command, its risk and how to answer |
| W4 | Increase Contrast | Deeper colours, solid card edges |
| W5 | Dark and light mode | Readable everywhere |

## 14. Edge conditions

| ID | Case | Expected |
|---|---|---|
| E1 | Claude Code updates while Heydot runs | Sessions still read; Health re-checks |
| E2 | Two prompts from two sessions at once | Each answer goes to its own session |
| E3 | Sleep and wake with sessions running | States catch up; no duplicate alerts |
| E4 | Low Power Mode / battery | Slower polling; still correct |
| E5 | External display without a notch | Alerts under Dot on that screen |
| E6 | Network off | Usage from the tap still shows; status line fails quietly |
| E7 | Very long names and paths | Truncated in the middle; tooltips show the whole |

---

## Results

Copy this table for each pass.

| Date | Heydot commit | Claude Code | Passed | Failed (IDs) | Not run (IDs) | Notes |
|---|---|---|---|---|---|---|
| 2026-12-04 | launch-test-fixes | 2.1.336 | K6 K7 K8 Q2 Q4 Q5 A5 H4 H5 | – | S3 D1 N3 (manual) | Fix pass for round 3 issues |
