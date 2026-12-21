#!/usr/bin/env python3
"""session-ready.py <sessionId> [pid] — is this session safe to restart right now?

Prints one line:  <state> \\t <busy kinds or -> \\t <what it is waiting for, or -> \\t <phantom kinds or ->
  idle    between turns; restart it
  asked   its turn ENDED with a question to you in prose. The daemon calls this "blocked", but
          the question is just the last message of the conversation, and a restart keeps the
          conversation -- so it is as safe to restart as idle.
  blocked a TOOL CALL is waiting on you (a permission prompt, AskUserQuestion). A restart would
          cut that off: never restart it.
  active  mid-turn
  ?       no job record

Why two words for "waiting on you": the daemon's tempo "blocked" covers both of the cases above. A restart
that skipped all of it would skip every session whose last message asked something, which is most idle
sessions. The two are told apart from the transcript: a tool_use with no matching tool_result yet is a
pending call. Also: a resumed session that was never prompted reports "blocked" with needs "send a prompt
to start"; that is idle.

Phantom work: the daemon can go on counting a `local_bash` for a session after its last background command
is gone, and a restart that waits for it waits forever. A background command is a shell under the session's
process (the Bash tool keeps its shell as the parent), so given the pid, a `local_bash` with no shell
anywhere below it is reported in the fourth field instead of as busy. Language servers and caffeinate are
not shells. Without a pid nothing is dropped.
"""
import collections, glob, json, os, sys

sid = sys.argv[1] if len(sys.argv) > 1 else ""
home = os.path.expanduser("~")
try: d = json.load(open(os.path.join(home, ".claude/jobs", sid[:8], "state.json")))
except Exception: print("?\t-\t-"); sys.exit()

kinds = [k for k in ((d.get("inFlight") or {}).get("kinds") or []) if k != "artifact_watch"]
pid = sys.argv[2] if len(sys.argv) > 2 else ""


def has_shell_below(root):
    import subprocess
    try: out = subprocess.run(["ps", "-axo", "pid=,ppid=,comm="], capture_output=True, text=True).stdout
    except Exception: return True          # cannot look: assume the command is real
    kids = {}
    for l in out.splitlines():
        f = l.split(None, 2)
        if len(f) == 3: kids.setdefault(f[1], []).append((f[0], os.path.basename(f[2].strip()).lstrip("-")))
    todo = [root]
    while todo:
        for k, c in kids.get(todo.pop(), []):
            if c in ("zsh", "bash", "sh", "dash", "fish"): return True
            todo.append(k)
    return False


phantom = []
if pid and "local_bash" in kinds and not has_shell_below(pid):
    kinds = [k for k in kinds if k != "local_bash"]; phantom = ["local_bash"]
needs = (d.get("needs") or "").replace("\t", " ").replace("\n", " ")[:120]
t = d.get("tempo") or "?"


def pending_tool_calls():
    files = glob.glob(os.path.join(home, ".claude/projects/*/%s.jsonl" % sid))
    if not files: return 0
    pend = set()
    for line in collections.deque(open(files[0], errors="replace"), maxlen=400):
        if '"tool_use"' not in line and '"tool_result"' not in line: continue
        try: m = json.loads(line)
        except ValueError: continue
        for x in (m.get("message") or {}).get("content") or []:
            if not isinstance(x, dict): continue
            # A call record with no timestamp is conversation REPLAYED into the file (a resume appends
            # it), and its result sits earlier, outside this window. Counting those reads a session as
            # "blocked" on calls that were all answered long ago. A live call is timestamped.
            if x.get("type") == "tool_use" and m.get("timestamp"): pend.add(x.get("id"))
            elif x.get("type") == "tool_result": pend.discard(x.get("tool_use_id"))
    return len(pend)


if t == "blocked":
    if needs.startswith("send a prompt"): t = "idle"
    elif not pending_tool_calls(): t = "asked"
print("\t".join([t, ",".join(kinds) or "-", needs or "-", ",".join(phantom) or "-"]))
