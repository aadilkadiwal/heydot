#!/usr/bin/env python3
"""Heydot's bridge to Claude Code.

    hook.py permission                   PermissionRequest: answer from Heydot
    hook.py question                     PreToolUse for AskUserQuestion|ExitPlanMode
    hook.py guard                        PreToolUse for Bash: your risky words always ask
    hook.py event <Event>                activity for the session list (fire and forget)
    hook.py install | uninstall | check  manage these hooks in ~/.claude/settings.json

Claude Code keeps its own prompt on screen while a hook waits, so if Heydot isn't running or
there's no answer, this prints nothing and the prompt in the terminal works as usual.
Python 3.9 standard library only (what ships with macOS).
"""
import json
import shlex
import os
import shutil
import socket
import sys

HOME = os.path.expanduser("~")
DATA = os.path.join(HOME, ".claude", "heydot")
SOCKET = os.path.join(DATA, "approvals.sock")
HOOK = os.path.join(DATA, "hook.py")
# Heydot keeps Settings' risky words here so they apply even when Heydot isn't running.
RISKY = os.path.join(DATA, "risky-words.json")
# Must stay under the hook timeouts written below (600 and QUESTION_WAIT + 10).
WAIT = 590
# A PreToolUse hook holds back Claude Code's own question or plan dialog while it waits. Long enough to
# read a plan; the card counts down and its terminal button lets go at once.
QUESTION_WAIT = 120

CLAUDE_SETTINGS = os.path.join(HOME, ".claude", "settings.json")


def send(message, wait=0):
    try:
        if os.stat(SOCKET).st_uid != os.getuid():
            return None
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
            s.settimeout(wait or 1)
            s.connect(SOCKET)
            # One line. While waiting our side stays open: Heydot takes end-of-file to mean we've gone away.
            s.sendall(json.dumps(message).encode() + b"\n")
            if not wait:
                return None
            raw = b"".join(iter(lambda: s.recv(65536), b""))
        reply = json.loads(raw.decode() or "{}")
        return reply if isinstance(reply, dict) and reply else None
    except Exception:
        return None


def ask(kind, payload, held=None):
    # Held: Claude Code shows nothing while we wait, so the wait is short and Heydot counts it down.
    held = kind != "permission" if held is None else held
    wait = QUESTION_WAIT if held else WAIT
    message = {"kind": kind, "payload": payload}
    if held:
        message["wait"] = wait
    return send(message, wait=wait)


def out(event, body):
    print(json.dumps({"hookSpecificOutput": dict(hookEventName=event, **body)}))


def permission(payload):
    tool = payload.get("tool_name")
    if tool in ("AskUserQuestion", "ExitPlanMode"):
        dialog(tool, payload)
        return
    reply = ask("permission", payload)
    if not reply:
        return
    if reply.get("decision") == "allow":
        decision = {"behavior": "allow"}
        updates = []
        if reply.get("always"):
            # Exactly the rule Claude Code itself suggested for this prompt, kept where you picked.
            scope = reply.get("scope")
            updates += [dict(s, destination=scope) if scope in ("session", "localSettings", "userSettings") else s
                        for s in payload.get("permission_suggestions") or []
                        if isinstance(s, dict) and s.get("type") == "addRules" and s.get("behavior") == "allow"]
        if reply.get("directories"):
            updates += [s for s in payload.get("permission_suggestions") or []
                        if isinstance(s, dict) and s.get("type") == "addDirectories"]
        if reply.get("mode") == "acceptEdits":
            updates.append({"type": "setMode", "mode": "acceptEdits", "destination": "session"})
        if updates:
            decision["updatedPermissions"] = updates
        out("PermissionRequest", {"decision": decision})
    elif reply.get("decision") == "deny":
        out("PermissionRequest", {"decision": {"behavior": "deny", "message": denied(reply)}})


def dialog(tool, payload):
    # The question hook (PreToolUse) normally showed this already. Claude Code sometimes skips that hook, for a tool it
    # has just loaded through ToolSearch, and asks here instead; Heydot answers "terminal" at once if it already asked.
    tool_input = payload.get("tool_input")
    if not isinstance(tool_input, dict):
        return
    # Not held: the terminal shows its own dialog alongside, and whichever is answered first counts.
    reply = ask("plan" if tool == "ExitPlanMode" else "question", payload, held=False)
    if not reply:
        return
    if tool == "ExitPlanMode" and reply.get("decision") == "allow":
        decision = {"behavior": "allow", "updatedInput": tool_input}
        if reply.get("mode") == "default":
            decision["updatedPermissions"] = [{"type": "setMode", "mode": "default", "destination": "session"}]
        out("PermissionRequest", {"decision": decision})
    elif tool == "ExitPlanMode" and reply.get("decision") == "deny":
        out("PermissionRequest", {"decision": {"behavior": "deny", "message": denied(reply)}})
    elif tool == "AskUserQuestion":
        answers = reply.get("answers")
        asked = [q.get("question") for q in tool_input.get("questions") or [] if isinstance(q, dict)]
        if isinstance(answers, dict) and asked and all(isinstance(answers.get(q), str) and answers.get(q) for q in asked):
            out("PermissionRequest", {"decision": {"behavior": "allow",
                                                   "updatedInput": dict(tool_input, answers={q: answers[q] for q in asked})}})


def denied(reply):
    # Claude Code shows a hook's reason after "hook error:", so it must read as a choice, not a failure.
    message = reply.get("message")
    if isinstance(message, str) and message.strip():
        return "Denied from Heydot: " + message.strip()
    return "Denied from Heydot"


def question(payload):
    tool = payload.get("tool_name") or ""
    tool_input = payload.get("tool_input")
    if not isinstance(tool_input, dict):
        return
    # Both tools need updatedInput along with the allow, or the terminal dialog shows anyway.
    if tool == "ExitPlanMode":
        reply = ask("plan", payload)
        # A bare allow here puts back the mode from before plan mode (accept edits, if Shift+Tab passed through it), and
        # this hook can't set one. Left unanswered, Claude Code asks the permission hook, which Heydot answers at once.
        if reply and reply.get("decision") == "allow" and reply.get("mode") != "default":
            out("PreToolUse", {"permissionDecision": "allow", "updatedInput": tool_input})
    elif tool == "AskUserQuestion":
        reply = ask("question", payload)
        answers = (reply or {}).get("answers")
        asked = [q.get("question") for q in tool_input.get("questions") or [] if isinstance(q, dict)]
        if isinstance(answers, dict) and asked and all(isinstance(answers.get(q), str) and answers.get(q) for q in asked):
            out("PreToolUse", {"permissionDecision": "allow",
                               "updatedInput": dict(tool_input, answers={q: answers[q] for q in asked})})


def guard(payload):
    command = (payload.get("tool_input") or {}).get("command")
    if not isinstance(command, str):
        return
    try:
        with open(RISKY) as f:
            words = json.load(f)
    except Exception:
        return
    hit = next((w.strip() for w in words if isinstance(w, str) and w.strip() and w.strip().lower() in command.lower()), None)
    if not hit:
        return
    # Auto and bypass modes settle an "ask" without showing a prompt, so Heydot asks you here instead.
    if payload.get("permission_mode") in ("auto", "bypassPermissions"):
        reply = ask("permission", payload, held=True) or {}
        if reply.get("decision") == "allow":
            out("PreToolUse", {"permissionDecision": "allow"})
            return
        if reply.get("decision") == "deny":
            out("PreToolUse", {"permissionDecision": "deny", "permissionDecisionReason": denied(reply)})
            return
    # "ask" beats allow rules and read-only auto-approval, so the prompt (and Heydot's card) shows.
    out("PreToolUse", {"permissionDecision": "ask",
                       "permissionDecisionReason": "Contains \u201c%s\u201d, a word you marked risky in Heydot" % hit})


def event(name, payload):
    keep = ("session_id", "tool_name", "tool_input", "agent_id", "permission_mode")
    data = {k: payload[k] for k in keep if k in payload}
    # Only a question's answers: other tools' output can be large and isn't needed.
    response = payload.get("tool_response")
    if payload.get("tool_name") == "AskUserQuestion" and isinstance(response, dict) and isinstance(response.get("answers"), dict):
        data["tool_response"] = {"answers": response["answers"]}
    send({"kind": "event", "event": name, "payload": data})


def load(path):
    try:
        with open(path) as f:
            data = json.load(f)
        return data if isinstance(data, dict) else None
    except FileNotFoundError:
        return {}
    except Exception:
        return None


def save(path, data):
    # Write through a symlinked settings.json (dotfiles) instead of replacing the link with a file.
    path = os.path.realpath(path)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    if os.path.exists(path) and not os.path.exists(path + ".heydot-backup"):
        shutil.copy2(path, path + ".heydot-backup")
    with open(path + ".tmp", "w") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
    os.replace(path + ".tmp", path)


def ours(handler):
    # By the script's path, so every older form of our command is found and replaced too.
    return isinstance(handler, dict) and "heydot/hook.py" in str(handler.get("command", ""))


def without_ours(hooks):
    out = {}
    for event, groups in (hooks if isinstance(hooks, dict) else {}).items():
        # Not a list: not ours and not ours to judge, so it stays exactly as the user wrote it.
        if not isinstance(groups, list):
            out[event] = groups
            continue
        kept = []
        for g in groups:
            inner = g.get("hooks") if isinstance(g, dict) and isinstance(g.get("hooks"), list) else []
            mine = [h for h in inner if ours(h)]
            if not mine:
                kept.append(g)
            elif len(mine) < len(inner):
                kept.append(dict(g, hooks=[h for h in inner if not ours(h)]))
        if kept:
            out[event] = kept
    return out


def cmd(*args):
    # If the script is gone, do nothing: python3 exits 2 on a missing file, which Claude Code reads as "block".
    # Decisions travel as JSON on stdout with exit 0, so passing python's own status through is safe.
    return '[ ! -f "%s" ] || /usr/bin/python3 "%s" %s' % (HOOK, HOOK, " ".join(args))


def claude_hooks():
    def group(command, matcher=None, timeout=600, run_async=False):
        h = {"type": "command", "command": command, "timeout": timeout}
        if run_async:
            h["async"] = True
        return dict({"matcher": matcher} if matcher else {}, hooks=[h])
    # Activity runs in the background, so it never delays a tool call.
    activity = {e: [group(cmd("event", e), timeout=10, run_async=True)]
                for e in ("PostToolUse", "SubagentStart", "SubagentStop", "Stop")}
    return dict(activity,
                PermissionRequest=[group(cmd("permission"))],
                PreToolUse=[group(cmd("question"), matcher="AskUserQuestion|ExitPlanMode", timeout=QUESTION_WAIT + 10),
                            group(cmd("guard"), matcher="Bash", timeout=QUESTION_WAIT + 10),
                            group(cmd("event", "PreToolUse"), timeout=10, run_async=True)])


def install():
    os.makedirs(DATA, exist_ok=True)
    if os.path.abspath(__file__) != HOOK:
        shutil.copy2(__file__, HOOK)
    os.chmod(HOOK, 0o755)
    data = load(CLAUDE_SETTINGS)
    if data is None:
        print("  %s isn't valid JSON; fix it and try again" % CLAUDE_SETTINGS)
        sys.exit(1)
    hooks = without_ours(data.get("hooks"))
    for event, groups in claude_hooks().items():
        mine = hooks.get(event, [])
        hooks[event] = (mine if isinstance(mine, list) else [mine]) + groups
    data["hooks"] = hooks
    save(CLAUDE_SETTINGS, data)
    print("  hooks installed")


def uninstall():
    data = load(CLAUDE_SETTINGS)
    if data is None:
        print("  %s isn't valid JSON; fix it and run uninstall again" % CLAUDE_SETTINGS)
        return False
    if "hooks" not in data:
        return True
    hooks = without_ours(data["hooks"])
    count = lambda h: json.dumps(h).count("heydot/hook.py")
    # Nothing of ours there: leave the file exactly as it is.
    if count(hooks) == count(data["hooks"]):
        return True
    if hooks:
        data["hooks"] = hooks
    else:
        data.pop("hooks")
    # Emptied: a symlinked file (dotfiles) keeps its link and gets {}, a plain one goes as it came.
    if data or os.path.islink(CLAUDE_SETTINGS):
        save(CLAUDE_SETTINGS, data)
    else:
        os.remove(CLAUDE_SETTINGS)
    return True


def check():
    settings = load(CLAUDE_SETTINGS) or {}
    have = settings.get("hooks") if isinstance(settings.get("hooks"), dict) else {}
    listed = lambda v: v if isinstance(v, list) else []
    ok = all(sum(1 for g in listed(have.get(e)) for h in (listed(g.get("hooks")) if isinstance(g, dict) else []) if ours(h)) == len(groups)
             for e, groups in claude_hooks().items())
    line = settings.get("statusLine") if isinstance(settings.get("statusLine"), dict) else {}
    tap = os.path.join(DATA, "statusline-tap.sh")
    # Listed but deleted: Claude Code runs nothing and nothing reaches Heydot.
    report = {"claude": "ok" if ok and os.path.exists(HOOK) else "missing"}
    report["statusLine"] = "ok" if line.get("command") == shlex.quote(tap) and os.path.exists(tap) else "missing"
    print(json.dumps(report))


def main():
    args = sys.argv[1:]
    # Hooks an older version installed in other tools pass "--agent"; they get no answer and never wait.
    if "--agent" in args:
        return
    kind = args[0] if args else ""
    if kind in ("install", "check"):
        {"install": install, "check": check}[kind]()
        return
    if kind == "uninstall":
        sys.exit(0 if uninstall() else 1)
    try:
        payload = json.loads(sys.stdin.read() or "{}")
    except Exception:
        return
    if not isinstance(payload, dict):
        return
    if kind == "permission":
        permission(payload)
    elif kind == "question":
        question(payload)
    elif kind == "guard":
        guard(payload)
    elif kind == "event" and len(args) > 1:
        event(args[1], payload)


if __name__ == "__main__":
    try:
        main()
    except Exception:
        if len(sys.argv) > 1 and sys.argv[1] in ("install", "uninstall", "check"):
            raise
    sys.exit(0)
