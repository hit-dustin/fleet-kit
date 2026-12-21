#!/usr/bin/env python3
"""runner.py -- what `/fleet-run` (and `fleet run` in your own terminal) may run, decided in one place.

Optional: it is installed only with the `runner` feature. Without it, `/fleet-run` prints a queued command for
you to run by hand.

The fleet-kit mod hands this script the ids you typed after `/fleet-run`, `/fleet-check` or `/fleet-revert`. It runs
what is in `fleet waiting` and nothing else:
  queued  an OPEN item that has a command, named by its id (`w12`). Several ids may share a line.
  patch   an item whose command is a patch's apply line (`bash <path>/apply.sh`) also takes `--check` and
          `--revert` after its id, when the script itself has that mode. The item may be open, or closed in the
          last 24 hours (an undo is wanted after the apply, when the item is closed).
Every item is resolved before anything runs; if one is not runnable, nothing runs. They run in order and stop at
the first that fails. Anything else is refused with one line, and runs nothing.

What an id can NOT reach: a closed item's own command; an item with no command; a pinned script that changed
since it was queued, or a script that was never pinned; any line that is not on the list. The queue is the
review: every queued command was written by a session and listed for you before you send its id. A line that is
not on the list does not run here: ask a session to queue it, read it with `/fleet-show`, then send its id.

Why so narrow: a mod's process runs with no permission prompt and no classifier, and a message from the Claude
app is not provably your own hand. So this script never takes a command from a message, only an id.

IN YOUR TERMINAL: `fleet run w12 w15` (bin/fleet calls this script with --term and the ids) resolves and runs
them the same way: the same list, pins, order, stop at the first failure and log. Differences, because there it is
your own shell: the mode file is not read, there is no hourly limit and no time limit. It is for a plain terminal:
where the variable CLAUDECODE is set, which Claude Code sets for every shell it starts (a session's Bash tool, and
a `!` line typed in a session), it refuses and names `/fleet-run`. That stops a session's ordinary call; it is not
proof against a process that clears the variable, and a process cannot tell your typed line from a session's own.
So two more things keep sessions away from it, both outside this script: deny rules in your Claude Code settings
(the installer prints them) and the rules file your sessions read.

FEATURE: nothing runs unless ~/.claude/fleet-kit/features holds the line `runner` (`fleet feature on runner`).
MODE: ~/.claude/fleet-kit/state/runner-mode (`fleet runner shadow|live|off`) -- absent or anything else =
shadow (decide, log, run nothing); `live` runs; `off` decides nothing. A live run is capped at RATE (20) items
an hour, runs `/bin/bash -c <cmd>` in the session's cwd, and returns its output URL-masked and capped.
One message gets BUDGET seconds in all; an item that would start with none left is not started.

stdin  {"text": "! <ids>", "session": <id>, "cwd": <session cwd>}
stdout {"decision": queued|refused|off|ignored, "wid": "w12" | "w12,w15" | "", "ran": bool,
        "exit": int|null, "output": str, "note": str}
--term <id>...   no stdin; the output goes to stdout as text, a refusal to stderr. Exit: the last item's own
        exit code, 3 when nothing ran (refused), 124 when an item was stopped, 2 for no ids.
Every item is a line in ~/.claude/fleet-kit/log/runner.log: UTC, mode, session, decision, wid, ran, exit, line.
"""
import datetime, hashlib, json, os, re, shlex, signal, subprocess, sys, time

F = os.path.expanduser("~/.claude/fleet-kit")
INSTALLED = os.path.realpath(__file__) == os.path.realpath(os.path.join(F, "lib/runner.py"))
MODE_FILE = os.path.join(F, "state/runner-mode")
LOG = os.path.join(F, "log/runner.log")
WAITING = os.path.join(F, "lib/waiting.py")
RATE, TIMEOUT, CAP = 20, 540, 12000
# The mod waits 600 s for this script. A copy that is not the installed file may shorten the budget (its tests do);
# the installed file ignores the variable, and nothing can lengthen it.
try: BUDGET = 540 if INSTALLED else max(1, min(540, int(os.environ.get("FKR_BUDGET", "540"))))
except ValueError: BUDGET = 540
MASK = re.compile(r'([A-Za-z][A-Za-z0-9+.-]*://)(?:[^/?#\s]*@)?([A-Za-z0-9._-]+(?::[0-9]+)?)?\S*')
NAME = re.compile(r"^w[0-9]+$")
# A patch's apply line as it is queued (`bash <path>/apply.sh`, or the path alone), and the two modes it may carry.
PATCH = re.compile(r"^(?:bash )?(\S+/apply\.sh)$")
VARIANT = re.compile(r"^(w[0-9]+) (--check|--revert)$")

def feature_on():
    """The `runner` line in <root>/features (`fleet feature on|off runner`). No file, or no line: off."""
    try:
        with open(os.path.join(F, "features")) as f: return "runner" in [l.strip() for l in f]
    except OSError: return False

def mode():
    try: m = open(MODE_FILE).read().strip()
    except OSError: return "shadow"
    return m if m in ("live", "off") else "shadow"

def log(m, sid, d, wid, ran, ex, line, state=None):
    """One row. state='start' marks a live run beginning. recent_runs() counts only 'ran', so a start row never
    counts against the hourly cap. The line is flattened and URL-masked. Returns False when the row was not written."""
    row = [datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"), m, sid[:8], d, wid or "-",
           state or ("ran" if ran else "-"), "-" if ex is None else str(ex),
           re.sub(r"[\t\r\n]+", " ", MASK.sub(r"\1\2/…", line))[:300]]
    try:
        os.makedirs(os.path.dirname(LOG), exist_ok=True)
        with open(LOG, "a") as f: f.write("\t".join(row) + "\n")
        return True
    except OSError: return False

def _ran_times():
    """The times of the mod's runs in the last hour, oldest first. A run in the terminal (`term`) is not one of them."""
    cut = (datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(hours=1)).strftime("%Y-%m-%dT%H:%M:%SZ")
    out = []
    try:
        with open(LOG) as f:
            for l in f:
                c = l.rstrip("\n").split("\t")
                if len(c) >= 6 and c[0] >= cut and c[5] == "ran" and not c[1].startswith("term"): out.append(c[0])
    except OSError: return []
    return sorted(out)

def recent_runs(): return len(_ran_times())

def room_at(k):
    """When the k-th oldest run of the last hour leaves it, as a local time; '' if the log cannot say."""
    ts = _ran_times()
    if k < 1 or len(ts) < k: return ""
    try: t = datetime.datetime.strptime(ts[k - 1], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=datetime.timezone.utc)
    except ValueError: return ""
    return (t + datetime.timedelta(hours=1, seconds=59)).astimezone().strftime("%H:%M %Z").strip()   # the minute after

def read_queue():
    """The queue as `fleet waiting --json --all` gives it: the open items and the ones closed in the last 24 hours.
    A closed item's own command never runs; its patch modes may."""
    r = subprocess.run(["python3", "-I", WAITING, "--json", "--all"], capture_output=True, text=True, timeout=60)
    if r.returncode: raise RuntimeError("fleet waiting --json exit %d" % r.returncode)
    d = json.loads(r.stdout)
    return d.get("decisions") or []

# Script pins: the same scripts_of() as lib/waiting.py, which records each script's sha256 at `add`. Keep them alike.
INTERP = {"bash", "sh", "zsh", "python3", "python"}
def scripts_of(cmd):
    c = (cmd or "").strip()
    if c.startswith("!"): c = c[1:].strip()
    try:
        lx = shlex.shlex(c, posix=True, punctuation_chars=True); lx.whitespace_split = True; toks = list(lx)
    except ValueError: return ["(unparseable command)"]
    segs, cur = [], []
    for t in toks:
        if t and set(t) <= set("&|;()"): segs.append(cur); cur = []
        else: cur.append(t)
    segs.append(cur); out = []
    for t in segs:
        while t and (re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", t[0]) or t[0] == "env"): t = t[1:]
        if not t: continue
        if os.path.basename(t[0]) in INTERP:
            rest = t[1:]
            if "-c" in rest: continue
            f = next((a for a in rest if not a.startswith("-")), None)
            if f: out.append(os.path.expanduser(f))
        elif "/" in t[0]: out.append(os.path.expanduser(t[0]))
    return out

def pin_check(item):
    """'' when every script the item runs still matches the sha256 recorded at `add`; else the refusal."""
    wid = item.get("id", "?"); who = "the session that queued it does that; nothing for you to do"
    try: pins = {p: h for h, p in json.loads(item.get("pin") or "[]")}
    except (ValueError, TypeError): pins = {}
    for p in scripts_of(item.get("cmd", "")):
        if p not in pins: return "%s: its script wasn't pinned when it was queued: re-queue (%s)" % (wid, who)
    for p, want in pins.items():          # the scripts and any helpers pinned beside them
        try:
            with open(p, "rb") as f: h = hashlib.sha256(f.read()).hexdigest()
        except OSError: return "%s: script changed since queueing: re-queue (%s is gone; %s)" % (wid, os.path.basename(p), who)
        if h != want: return "%s: script changed since queueing: re-queue (%s changed; %s)" % (wid, os.path.basename(p), who)
    return ""

def bare(cmd):
    """A queue item's command as bash takes it: ends trimmed, a leading `!` gone."""
    c = (cmd or "").strip()
    return c[1:].strip() if c.startswith("!") else c

def variant(base, flag, decisions):
    """`<id> --check | --revert` for a patch's apply line -> (wid, the command, the refusal). The item may be open
    or closed in the last 24 hours. The script must be the one that was queued (pin) and must itself know the mode:
    an apply.sh that ignores its arguments would install on `--check`."""
    its = [x for x in decisions if x.get("id") == base]
    if not its: return base, "", "%s is not in the queue" % base
    x = its[0]; cmd = bare(x.get("cmd")); tag = "%s:%s" % (base, flag[2:])
    pm = PATCH.match(cmd)
    if not pm: return tag, "", "%s is not a patch's apply line, and only that takes %s" % (base, flag)
    why = pin_check(x)
    if why: return tag, "", why
    try:
        with open(os.path.expanduser(pm.group(1)), errors="replace") as f: knows = flag in f.read()
    except OSError: knows = False
    if not knows: return tag, "", "%s: its script has no %s mode, so the line is not run with it" % (base, flag)
    return tag, cmd + " " + flag, ""

def resolve(part, decisions):
    """One id, or an id with a patch mode -> (wid, the command to run, the refusal); one of the last two is ''."""
    m = VARIANT.match(part)
    if m: return variant(m.group(1), m.group(2), decisions)
    its = [x for x in decisions if x.get("id") == part]
    if not its: return part, "", "%s is not in the queue" % part
    x = its[0]
    if x.get("state") != "open": return part, "", "%s is closed" % part
    cmd = bare(x.get("cmd"))
    if not cmd: return part, "", "%s has no command: it is a question, answer it in words" % part
    if "\n" in cmd or "\r" in cmd:
        return part, "", "%s: its command spans lines: ask the session that queued it to queue it as a script" % part
    why = pin_check(x)
    return (part, "", why) if why else (part, cmd, "")

NOT_IDS = ("not a line of queue ids: only what `fleet waiting` lists runs, by its id (w12), or an id with --check or "
           "--revert after it. Ask a session to queue the line, then send its id")
def parts_of(body):
    """The message after its first "! " -> (the items it asks for, the refusal). Ids may share a line; an id with
    a mode is a line of its own; every further line is its own `! ` line."""
    parts = []
    for i, l in enumerate(x.strip() for x in body.split("\n")):
        if not l: continue
        if i:
            if not l.startswith("! "): return [], "one line of ids only; several lines need a `! ` at the start of each"
            l = l[2:].strip()
            if not l: continue
        if l.startswith("fleet run "): l = l[10:].strip()      # the terminal's form, taken here too
        if not l: continue
        toks = l.split()
        if all(NAME.match(t) for t in toks): parts += toks
        elif VARIANT.match(" ".join(toks)): parts.append(" ".join(toks))
        else: return [], NOT_IDS
    if not parts: return [], "nothing to run after the `!`"
    dup = sorted({p for p in parts if parts.count(p) > 1})
    if dup: return [], "%s is asked for twice in one message" % dup[0]
    return parts, ""

def run_cmd(cmd, wd, lim, term):
    """Run one queued line -> (exit code or None, stdout, stderr, note). From the mod the command gets a process
    group of its own, so the time limit stops everything it started and not only its shell. In the terminal it
    stays in yours, so Ctrl-C reaches it; there is no time limit there."""
    p = subprocess.Popen(["/bin/bash", "-c", cmd], cwd=wd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                         stderr=subprocess.PIPE, text=True, start_new_session=not term)
    try:
        so, se = p.communicate(timeout=lim)
        return p.returncode, so or "", se or "", ""
    except subprocess.TimeoutExpired:
        try: os.killpg(p.pid, signal.SIGKILL) if not term else p.kill()
        except OSError: pass
        try: so, se = p.communicate(timeout=10)
        except (subprocess.TimeoutExpired, OSError, ValueError): so, se = "", ""
        return None, so or "", se or "", "still running after %ds; killed" % round(lim or 0)

def finish(out, term):
    """The answer: JSON for the mod; in the terminal the output as text, a refusal on stderr, and an exit code."""
    if not term: print(json.dumps(out)); return 0
    if out["output"]: sys.stdout.write(out["output"] if out["output"].endswith("\n") else out["output"] + "\n")
    if not out["ran"]:
        sys.stderr.write("fleet run: nothing ran: %s\n" % (out["note"] or out["decision"])); return 3
    if out["exit"] is None: sys.stderr.write("fleet run: %s\n" % (out["note"] or "stopped")); return 124
    return int(out["exit"])

def main():
    term = len(sys.argv) > 1 and sys.argv[1] == "--term"
    if term:
        if len(sys.argv) < 3:
            sys.stderr.write("usage: fleet run <id>...   e.g. fleet run w12 w15; fleet run w12 --check\n"); return 2
        req = {"text": "! " + " ".join(sys.argv[2:]), "session": os.environ.get("CLAUDE_CODE_SESSION_ID", "") or "term", "cwd": os.getcwd()}
    else:
        try: req = json.load(sys.stdin)
        except ValueError: req = {}
    if not isinstance(req, dict): req = {}
    text, sid, cwd = str(req.get("text", "")), str(req.get("session", "")), str(req.get("cwd", "")) or os.getcwd()
    out = {"decision": "ignored", "wid": "", "ran": False, "exit": None, "output": "", "note": ""}
    # In the terminal the mode file is not read.
    m = "term" if term else mode()
    if not text.startswith("! "): return finish(out, term)
    line = text[2:].strip()
    if term and os.environ.get("CLAUDECODE"):
        # A shell that Claude Code started: a session's Bash tool, or a `!` line in a session. Not a plain terminal.
        out.update(decision="refused", note="this shell was started by Claude Code (CLAUDECODE is set), and `fleet run` is "
                   "for a plain terminal. In a session, the person it works for types /fleet-run <id> themselves")
        log("term:cc", sid, "refused", "", False, None, line); return finish(out, term)
    if not feature_on():
        out.update(decision="off", note="the runner feature is off (`fleet feature on runner` switches it on)")
        log(m, sid, "off", "", False, None, line); return finish(out, term)
    if m == "off":
        out.update(decision="off", note="the runner is off (`fleet runner live` switches it on)")
        log(m, sid, "off", "", False, None, line); return finish(out, term)
    items = []                              # (wid, the command bash gets)
    parts, why = parts_of(text[2:])
    if why: out.update(decision="refused", note=why)
    else:
        try:                                # the queue is read once; every item resolves, or none runs
            q = read_queue(); res = [resolve(p, q) for p in parts]
        except Exception as e:
            res = []; out.update(decision="refused", note="could not read the queue (%s)" % type(e).__name__)
        bad = [(w, y) for w, c, y in res if y]
        if bad:
            out.update(decision="refused", wid=",".join(w for w, y in bad if w),
                       note="; ".join(y for w, y in bad) + ("; nothing ran" if len(res) > 1 else ""))
        elif res:
            items = [(w, c) for w, c, y in res]
            seen = [w for w, c in items]
            if len(set(seen)) != len(seen):
                items = []; out.update(decision="refused", note="one item is asked for twice in one message; nothing ran")
            else: out.update(decision="queued", wid=",".join(seen))
    if out["decision"] == "queued":
        n = 0 if term else recent_runs()
        if m != "live" and not term:
            out["note"] = "shadow: would run queued " + out["wid"].replace(",", ", ") + "; nothing ran (`fleet runner live` switches it on)"
        elif not term and len(items) > RATE:
            out.update(decision="refused", note="this message asks for %d runs (cap %d an hour): send fewer; nothing ran" % (len(items), RATE))
        elif not term and len(items) == 1 and n >= RATE:
            out.update(decision="refused", note="%d runs in the last hour (cap %d): the hour has room at %s; send it again then"
                                                % (n, RATE, room_at(n + 1 - RATE) or "some point in the next hour"))
        elif not term and n + len(items) > RATE:
            out.update(decision="refused", note="%d runs in the last hour and this message asks for %d more (cap %d an hour): "
                                                "send fewer now, or all of them at %s; nothing ran"
                                                % (n, len(items), RATE, room_at(n + len(items) - RATE) or "some point in the next hour"))
        else:
            deadline = time.monotonic() + (10 ** 9 if term else BUDGET)      # in the terminal: your shell, no time limit
            each = max(800, CAP // len(items)); chunks = []; done = 0; stop = ""
            wd = cwd if os.path.isdir(cwd) else None
            for wid, cmd in items:
                left = deadline - time.monotonic()
                if left < 5: stop = "out of time before %s" % wid; break
                # The hourly cap is counted from the log, so a run that cannot be logged is not started.
                if not log(m, sid, out["decision"], wid, False, None, cmd, state="start"):
                    stop = "the runner's log cannot be written, so %s was not started" % wid; break
                lim = None if term else min(TIMEOUT, left)
                try: ex, so, se, note = run_cmd(cmd, wd, lim, term)
                except OSError as e: ex, so, se, note = None, "", "", "could not be started (%s)" % type(e).__name__
                o = MASK.sub(r"\1\2/…", so + (("\n[stderr]\n" + se) if se else ""))
                log(m, sid, out["decision"], wid, True, ex, cmd); done += 1
                out.update(ran=True, exit=ex)
                if len(o) > each: o = o[:each] + "\n… (%d more chars cut)" % (len(o) - each)
                chunks.append("[%s] $ %s\n%s%s[%s] %s" % (wid, MASK.sub(r"\1\2/…", cmd), o, "" if not o or o.endswith("\n") else "\n",
                                                         wid, note or "exit %s" % ex))
                if ex != 0:
                    stop = "stopped at %s (%s)" % (wid, note or "exit %s" % ex)
                    break
            rest = [w for w, c in items[done:]]
            out["note"] = "ran %d of %d%s%s" % (done, len(items), ("; " + stop) if stop else "",
                                                ("; not started: " + ", ".join(rest)) if rest else "")
            if done: out["output"] = "\n".join(chunks + [out["note"]])   # the mod passes the output on, not the note
            return finish(out, term)
    if not out["ran"]:
        log(m, sid, out["decision"], out["wid"], False, None, line)
    return finish(out, term)

if __name__ == "__main__":
    sys.exit(main())
