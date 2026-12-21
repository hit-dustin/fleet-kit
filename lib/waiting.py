#!/usr/bin/env python3
"""fleet waiting — what is waiting on you: lines to run and questions to answer, queued by your sessions.

  fleet waiting                         the queue, now
  fleet waiting add --from <who> --what "<one line>" [--cmd "<exact command>"]
                                        a script --cmd runs (`bash <path>`, `<path>`) is pinned: add prints its sha256,
                                        and the runner refuses the item if the file changes after this; so are
                                        .sh/.py/.yaml/... files beside it that its text names (its helpers)
  fleet waiting done <id> [--note "<what was decided>"]
  fleet waiting --json | --count | --all (also items closed in the last 24h)

Why: a session that needs you ends its turn with a command or a question, and that sits in a transcript you may not
open for a day. Here it goes in one list instead. A session queues what only you can do (a permission, a risky
command, a decision), gives you the id, and carries on with the rest. You read the list in one place:
`fleet waiting` in a terminal, or `/fleet-run` and `/fleet-show <id>` in any session.

The file is ~/.claude/fleet-kit/state/waiting.tsv, one item a line, times in UTC. Times shown to people use the
time zone in config.json ("tz", an IANA name), or the machine's own.
"""
import datetime, fcntl, hashlib, json, os, re, shlex, subprocess, sys

H = os.path.expanduser("~"); F = os.path.join(H, ".claude/fleet-kit")
Q = os.path.join(F, "state/waiting.tsv")
COLS = ["id", "ts", "from", "session", "state", "what", "cmd", "closed", "note", "pin"]
now = datetime.datetime.now(datetime.timezone.utc)

def config():
    try:
        with open(os.path.join(F, "config.json")) as f: d = json.load(f)
        return d if isinstance(d, dict) else {}
    except (OSError, ValueError): return {}
CFG = config()
def zone():
    name = CFG.get("tz")
    if isinstance(name, str) and name:
        try:
            import zoneinfo
            return zoneinfo.ZoneInfo(name)
        except Exception: pass
    return None                      # None = the machine's own zone (datetime.astimezone)
TZ = zone()

def ts(s):
    try: return datetime.datetime.fromisoformat(s.replace("Z", "+00:00"))
    except ValueError: return None
def shown(s):
    t = ts(s or "")
    return t.astimezone(TZ).strftime("%Y-%m-%d %H:%M %Z").strip() if t else (s or "?")
def day(s):
    t = ts(s or "")
    return t.astimezone(TZ).strftime("%m-%d") if t else "--"
def age(s):
    t = ts(s or "")
    if not t: return "?"
    m = int((now - t).total_seconds() // 60)
    return "%dm" % m if m < 60 else "%dh" % (m // 60) if m < 48 * 60 else "%dd" % (m // 1440)
def clean(s): return re.sub(r"[\t\r\n]+", " ", s or "").strip()

# --- the queue file -------------------------------------------------------------------------------------
def load():
    if not os.path.exists(Q): return []
    out = []
    for l in open(Q, errors="replace"):
        c = l.rstrip("\n").split("\t")
        if c[0] == "id" or len(c) < 6: continue
        out.append(dict(zip(COLS, c + [""] * (len(COLS) - len(c)))))
    return out
def save(items):
    tmp = Q + ".new"
    with open(tmp, "w") as f:
        f.write("\t".join(COLS) + "\n")
        for it in items: f.write("\t".join(clean(it.get(k, "")) for k in COLS) + "\n")
    os.replace(tmp, Q)
class Lock:
    def __enter__(self):
        os.makedirs(os.path.dirname(Q), exist_ok=True)
        self.f = open(Q + ".lock", "w"); fcntl.flock(self.f, fcntl.LOCK_EX); return self
    def __exit__(self, *a): fcntl.flock(self.f, fcntl.LOCK_UN); self.f.close()

# --- script pins ----------------------------------------------------------------------------------------
# The runner runs a queued line with no reviewer in between. The line is matched by its id, but a line like
# `bash <script>` runs whatever the file holds at that moment, so `add` records each script's sha256 and the
# runner refuses the line if the file changed since. Only the top-level file and the helpers it names beside it
# are pinned: a script it sources from elsewhere isn't. Keep queued scripts self-contained.
# lib/runner.py carries the same scripts_of(); keep them alike.
INTERP = {"bash", "sh", "zsh", "python3", "python"}
def scripts_of(cmd):
    """The script files a queued command runs, one per `&&`/`||`/`;`/`|` segment that runs one."""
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
            if "-c" in rest: continue                          # a command string, not a file
            f = next((a for a in rest if not a.startswith("-")), None)
            if f: out.append(os.path.expanduser(f))
        elif "/" in t[0]: out.append(os.path.expanduser(t[0]))
    return out
HELPER_EXT = (".sh", ".bash", ".zsh", ".py", ".js", ".mjs", ".ts", ".rb", ".pl", ".sql", ".yaml", ".yml")
def helpers_of(script):
    """Files beside a script that its text names. They're pinned with it. One level only, and only code or
    manifest files, so a log the script writes next to itself never turns a re-run into a refusal."""
    d = os.path.dirname(script)
    try: txt = open(script, errors="replace").read(1000000); names = sorted(os.listdir(d))
    except OSError: return []
    out = []
    for n in names:
        p = os.path.join(d, n)
        if p == script or not n.endswith(HELPER_EXT) or not os.path.isfile(p): continue
        if re.search(r"(?<![\w.-])" + re.escape(n) + r"(?![\w.-])", txt): out.append(p)
    return out
def sha_of(path):
    with open(path, "rb") as f: return hashlib.sha256(f.read()).hexdigest()

def opt(args, name, need=False):
    if name in args:
        i = args.index(name)
        if i + 1 < len(args): return args[i + 1]
        sys.exit("fleet waiting: %s needs a value" % name)
    if need: sys.exit("fleet waiting: %s is required" % name)
    return ""

def roster_keys():
    try: return subprocess.run([os.path.join(F, "lib/roster.sh"), "keys"], capture_output=True, text=True, timeout=10).stdout.split()
    except (OSError, subprocess.SubprocessError): return []

def cmd_add(args):
    who = clean(opt(args, "--from", True)); what = clean(opt(args, "--what", True))
    if not who: sys.exit("fleet waiting: --from must say who is asking")
    if len(what) < 10: sys.exit("fleet waiting: --what must say what is waiting (10+ characters)")
    keys = roster_keys()
    if keys and who not in keys:
        print("fleet waiting: note: '%s' is not a roster key (%s)" % (who, " ".join(keys)), file=sys.stderr)
    with Lock():
        items = load()
        n = max([int(i["id"][1:]) for i in items if re.match(r"^w\d+$", i["id"])] + [0]) + 1
        cmd = clean(opt(args, "--cmd")); pins, warn = [], []
        for p in scripts_of(cmd):
            if not os.path.isabs(p): warn.append("%s is not an absolute or ~ path, so it isn't pinned" % p)
            elif not os.path.isfile(p): warn.append("%s doesn't exist, so it isn't pinned" % p)
            elif p not in [q for _, q in pins]:
                pins.append([sha_of(p), p])
                for h in helpers_of(p):
                    if h not in [q for _, q in pins]: pins.append([sha_of(h), h])
        items.append({"id": "w%d" % n, "ts": now.strftime("%Y-%m-%dT%H:%M:%SZ"), "from": who,
                      "session": os.environ.get("CLAUDE_CODE_SESSION_ID", "")[:8], "state": "open",
                      "what": what, "cmd": cmd, "closed": "", "note": "",
                      "pin": json.dumps(pins, separators=(",", ":")) if pins else ""})
        save(items)
    print("queued w%d: %s" % (n, what))
    tops = set(scripts_of(cmd))
    for h, p in pins: print("  pinned %s%s sha256 %s" % ("" if p in tops else "helper ", p.replace(H, "~"), h))
    for w in warn: print("  not pinned: %s. The runner will refuse this item; by hand it runs as written." % w)
    if pins: print("  Edit a pinned script after this and the runner refuses w%d: queue it again." % n)

def cmd_done(args):
    if not args or not re.match(r"^w\d+$", args[0]): sys.exit("usage: fleet waiting done <id> [--note \"...\"]")
    with Lock():
        items = load(); hit = [i for i in items if i["id"] == args[0]]
        if not hit: sys.exit("fleet waiting: no item %s" % args[0])
        if hit[0]["state"] != "open": print("%s was already closed %s" % (args[0], shown(hit[0]["closed"]))); return
        hit[0].update(state="done", closed=now.strftime("%Y-%m-%dT%H:%M:%SZ"),
                      note=clean(opt(args, "--note")) + (" [by %s]" % os.environ.get("CLAUDE_CODE_SESSION_ID", "")[:8]
                                                         if os.environ.get("CLAUDE_CODE_SESSION_ID") else ""))
        save(items)
    print("closed %s" % args[0])

def decisions(show_all):
    with Lock(): items = load()
    cut = (now - datetime.timedelta(hours=24)).strftime("%Y-%m-%dT%H:%M")
    out = [i for i in items if i["state"] == "open" or (show_all and i["closed"] >= cut)]
    for i in out: i["day"] = day(i["ts"]); i["age"] = age(i["ts"])
    return out

def main():
    a = sys.argv[1:]
    if a and a[0] in ("-h", "--help", "help"): print(__doc__.split("\n\nWhy")[0]); return
    if a and a[0] == "add": return cmd_add(a[1:])
    if a and a[0] == "done": return cmd_done(a[1:])
    unknown = [x for x in a if x not in ("--json", "--count", "--all")]
    if unknown: sys.exit("fleet waiting: unknown argument %s (see fleet waiting --help)" % unknown[0])
    ds = decisions("--all" in a); n = len([d for d in ds if d["state"] == "open"])
    if "--json" in a: print(json.dumps({"decisions": ds}, indent=1)); return
    if "--count" in a: print(n); return
    print("Waiting on you: %d   (%s)" % (n, now.astimezone(TZ).strftime("%Y-%m-%d %H:%M %Z").strip()))
    for d in ds:
        if d["state"] != "open": continue
        print("  %-6s %4s  from %s: %s" % (d["id"], d["age"], d["from"], d["what"]))
        if d["cmd"]: print("           $ %s" % d["cmd"])
    if not n: print("  nothing")
    closed = [d for d in ds if d["state"] != "open"]
    if closed:
        print("\nClosed in the last 24h: %d" % len(closed))
        for d in closed: print("  %-6s %s %s" % (d["id"], d["what"][:70], d["note"][:60]))

if __name__ == "__main__":
    main()
