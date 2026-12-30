#!/usr/bin/env bash
# test-kit.sh — the installer, the roster reader, the launcher and the queue tool, in a throwaway HOME with a
# stand-in `claude` on PATH. Nothing outside a fresh temp folder is read or written, no real session is started,
# and the runner is never called (its tests are tests/test-runner.sh).
#   bash tests/test-kit.sh          prints one line a check, then the totals; exit 1 if any failed
set -u
KIT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(cd "$(mktemp -d)" && pwd -P)" || exit 1
export HOME="$TMP/home"; mkdir -p "$HOME"
export FAKE="$TMP/fake"; mkdir -p "$FAKE" "$TMP/bin"
unset CLAUDE_CODE_SESSION_ID CLAUDECODE AWS_PROFILE AWS_SSO_LOGIN_PROFILE AWS_CONFIG_FILE
T="$HOME/.claude/fleet-kit"; FL="$T/bin/fleet"

# ---- the stand-in claude ------------------------------------------------------------------------
cat > "$TMP/bin/claude" <<'PY'
#!/usr/bin/env python3
import json, os, sys
FAKE = os.environ["FAKE"]; HOME = os.environ["HOME"]
AG = os.path.join(FAKE, "agents.json"); LOGF = os.path.join(FAKE, "calls.log")
def load():
    try: return json.load(open(AG))
    except Exception: return []
def save(rows):
    with open(AG, "w") as f: json.dump(rows, f)
def log(*a):
    with open(LOGF, "a") as f: f.write("\t".join(a) + "\n")
a = sys.argv[1:]
if a[:1] == ["--version"]:
    print(os.environ.get("FAKE_VERSION", "2.1.353") + " (Claude Code)"); sys.exit(0)
if a[:2] == ["agents", "--json"]:
    mode = os.environ.get("FAKE_AGENTS", "")
    if mode == "fail": sys.stderr.write("daemon is not running\n"); sys.exit(1)
    if mode == "junk": print("this is not json"); sys.exit(0)
    print(json.dumps(load())); sys.exit(0)
if a[:1] == ["--bg"]:
    rest = a[1:]; name = rest[rest.index("--name") + 1] if "--name" in rest else "untitled"
    nf = os.path.join(FAKE, "n"); n = (int(open(nf).read()) if os.path.exists(nf) else 0) + 1
    with open(nf, "w") as f: f.write(str(n))
    sid = "%08x-0000-4000-8000-%012x" % (0xa0000000 + n, n)
    proj = os.path.join(HOME, ".claude/projects/-fake"); os.makedirs(proj, exist_ok=True)
    tx = os.path.join(proj, sid + ".jsonl"); body = '{"type":"user"}\n'
    if "--resume" in rest:
        old = rest[rest.index("--resume") + 1]
        if os.path.exists(old): body = open(old).read()
    with open(tx, "w") as f: f.write(body)
    jd = os.path.join(HOME, ".claude/jobs", sid[:8]); os.makedirs(jd, exist_ok=True)
    with open(os.path.join(jd, "state.json"), "w") as f:
        json.dump({"cwd": os.getcwd(), "sessionId": sid, "tempo": "idle", "inFlight": {"kinds": []}, "needs": ""}, f)
    rows = load(); rows.append({"name": name, "sessionId": sid, "id": sid[:8], "pid": 40000 + n, "status": "idle", "cwd": os.getcwd()}); save(rows)
    log("bg", os.getcwd(), "\x1f".join(rest))
    print("Started background session " + sid[:8]); sys.exit(0)
if a[:1] in (["stop"], ["respawn"]) and len(a) > 1:
    rows = load(); hit = [r for r in rows if r["sessionId"] == a[1] or r["sessionId"].startswith(a[1])]
    log(a[0], a[1])
    if not hit: sys.stderr.write("no such session\n"); sys.exit(1)
    if a[0] == "stop":
        if os.environ.get("FAKE_STOP") != "stuck": hit[0]["pid"] = None; hit[0]["status"] = "stopped"
    else:
        hit[0]["pid"] = (hit[0]["pid"] or 50000) + 1000; hit[0]["status"] = "idle"
    save(rows); sys.exit(0)
if a[:1] == ["attach"]:
    log("attach", a[1] if len(a) > 1 else ""); sys.exit(0)
sys.stderr.write("stand-in claude: not handled: %s\n" % " ".join(a)); sys.exit(64)
PY
chmod 755 "$TMP/bin/claude"
export PATH="$TMP/bin:$PATH"
# helpers that edit the stand-in's state: forget a session wholly, add a second live row, set a job's tempo
cat > "$TMP/fk.py" <<'PY'
import json, os, shutil, sys
FAKE = os.environ["FAKE"]; HOME = os.environ["HOME"]; AG = os.path.join(FAKE, "agents.json")
rows = json.load(open(AG)) if os.path.exists(AG) else []
op, arg = sys.argv[1], sys.argv[2]
if op == "sid":            # the session id of the live row (or any row) with this title
    hit = [r for r in rows if r["name"] == arg and r["pid"]] or [r for r in rows if r["name"] == arg]
    print(hit[-1]["sessionId"] if hit else ""); sys.exit()
if op == "forget":
    rows = [r for r in rows if not r["sessionId"].startswith(arg)]
    shutil.rmtree(os.path.join(HOME, ".claude/jobs", arg[:8]), ignore_errors=True)
if op == "dup":
    src = [r for r in rows if r["name"] == arg][-1]
    rows.append(dict(src, sessionId="b" + src["sessionId"][1:], id="b" + src["id"][1:], pid=61234))
if op == "tempo":
    p = os.path.join(HOME, ".claude/jobs", arg[:8], "state.json"); d = json.load(open(p))
    d["tempo"] = sys.argv[3]; d["needs"] = sys.argv[4] if len(sys.argv) > 4 else ""
    d["inFlight"] = {"kinds": sys.argv[5].split(",") if len(sys.argv) > 5 and sys.argv[5] else []}
    json.dump(d, open(p, "w"))
if op == "clear": rows = []
json.dump(rows, open(AG, "w"))
PY
fk(){ python3 -I "$TMP/fk.py" "$@"; }
calls(){ local n; n="$(grep -c "^$1" "$FAKE/calls.log" 2>/dev/null)"; echo "${n:-0}"; }

pass=0; fail=0
ok(){ pass=$((pass+1)); printf 'ok    %s\n' "$1"; }
no(){ fail=$((fail+1)); printf 'FAIL  %s\n' "$1"; [ -z "${2:-}" ] || printf '%s\n' "$2" | head -12 | sed 's/^/        /'; }
has(){ case "$2" in *"$3"*) ok "$1" ;; *) no "$1" "wanted: $3
got: $2" ;; esac; }
lacks(){ case "$2" in *"$3"*) no "$1" "did not want: $3
got: $2" ;; *) ok "$1" ;; esac; }
eq(){ if [ "$2" = "$3" ]; then ok "$1"; else no "$1" "wanted: $3
got: $2"; fi; }
yes(){ if eval "$2"; then ok "$1"; else no "$1" "not true: $2"; fi; }
sha(){ shasum -a 256 "$1" | cut -d' ' -f1; }
tab="$(printf '\t')"

echo "# install"
out="$(bash "$KIT/install.sh" 2>&1)"; rc=$?
eq "install: exit 0" "$rc" 0
ver="$(cat "$T/KIT" 2>/dev/null)"
has "install: says where" "$out" "installed at $T"
yes "install: the launcher, the helpers and the mod are there" '[ -x "$FL" ] && [ -x "$T/lib/roster.sh" ] && [ -f "$T/lib/waiting.py" ] && [ -f "$T/lib/session-ready.py" ] && [ -f "$T/lib/conf.py" ] && [ -f "$T/mod/.claude-plugin/plugin.json" ] && [ -f "$T/mod/hooks/register.ts" ]'
yes "install: no runner on disk by default" '[ ! -e "$T/lib/runner.py" ]'
yes "install: no AWS login skill on disk by default" '[ ! -e "$T/skills" ] && [ ! -e "$T/mod/skills" ]'
eq "install: default features" "$(tr '\n' ' ' < "$T/features")" "queue compaction "
yes "install: KIT carries the mod's version" '[ -n "$ver" ] && grep -q "\"version\": \"$ver\"" "$T/mod/.claude-plugin/plugin.json"'
yes "install: config.json is JSON" 'python3 -I -c "import json,sys; json.load(open(sys.argv[1]))" "$T/config.json"'
eq "install: the command is linked" "$(readlink "$HOME/.local/bin/fleet")" "$T/bin/fleet"
yes "install: starter rules written, placeholders filled" '[ -f "$HOME/fleet/CLAUDE.md" ] && ! grep -q "{{" "$HOME/fleet/CLAUDE.md" && grep -q "The owner edits it" "$HOME/fleet/CLAUDE.md"'
yes "install: Claude Code settings are not created or touched" '[ ! -e "$HOME/.claude/settings.json" ]'
lacks "install: no deny rules printed without the runner" "$out" '"deny"'
has "install: compaction's shadow start is said" "$out" "fleet compaction live"

echo "# roster"
printf 'lead\tLead\t-\t-\t-\t-\napi\tAPI Team\t-\t%s/code/api,%s/code/missing\topus\thigh\nweb  Web  -  -  sonnet  -\nBad Key\tX\nlead\tSecond Lead\n' "$HOME" "$HOME" >> "$T/roster.tsv"
mkdir -p "$HOME/code/api"
R="$T/lib/roster.sh"
eq "roster: keys in file order" "$("$R" keys)" "lead api web"
eq "roster: a title with a space" "$("$R" get api title)" "API Team"
eq "roster: the default home" "$("$R" get api home)" "$HOME/fleet/api"
eq "roster: dirs, one a line" "$("$R" get api dirs | tr '\n' '|')" "$HOME/code/api|$HOME/code/missing|"
eq "roster: a line typed with spaces reads" "$("$R" get web model)" "sonnet"
eq "roster: - is the default" "$("$R" get lead model)" ""
eq "roster: key-of ignores case" "$("$R" key-of "api team")" "api"
yes "roster: has says no for a stranger" '! "$R" has nope'
nbad="$("$R" bad | wc -w | tr -d ' ')"
eq "roster: a bad key and a repeated key are reported, not read" "$nbad" 2

echo "# re-install keeps what is yours"
echo "# my note" >> "$T/config.json.note"; echo "mine" >> "$HOME/fleet/CLAUDE.md"
r1="$(sha "$T/roster.tsv")"; c1="$(sha "$T/config.json")"; u1="$(sha "$HOME/fleet/CLAUDE.md")"
"$FL" feature off compaction >/dev/null
out="$(bash "$KIT/install.sh" 2>&1)"; rc=$?
eq "re-install: exit 0" "$rc" 0
has "re-install: says updated" "$out" "updated at"
eq "re-install: roster unchanged" "$(sha "$T/roster.tsv")" "$r1"
eq "re-install: config unchanged" "$(sha "$T/config.json")" "$c1"
eq "re-install: rules unchanged" "$(sha "$HOME/fleet/CLAUDE.md")" "$u1"
eq "re-install: your feature choice stays" "$(tr '\n' ' ' < "$T/features")" "queue "
out="$(bash "$KIT/install.sh" --with runner 2>&1)"; rc=$?
eq "--with runner: exit 0" "$rc" 0
yes "--with runner: the runner is on disk" '[ -x "$T/lib/runner.py" ]'
eq "--with runner: added to what was chosen" "$(tr '\n' ' ' < "$T/features")" "queue runner "
eq "--with runner: 13 deny rules printed" "$(printf '%s\n' "$out" | grep -c '"Bash(')" 13
has "--with runner: with the real home" "$out" "Bash(python3 -I $HOME/.claude/fleet-kit/lib/runner.py:*)"
lacks "--with runner: no placeholder left" "$out" "__HOME__"
has "--with runner: says it starts in shadow" "$out" "in shadow"
yes "--with runner: settings still untouched" '[ ! -e "$HOME/.claude/settings.json" ]'
out="$(bash "$KIT/install.sh" --without runner --with compaction 2>&1)"; rc=$?
yes "--without runner: the runner is off disk again" '[ "$rc" = 0 ] && [ ! -e "$T/lib/runner.py" ]'
eq "--without runner: features follow" "$(tr '\n' ' ' < "$T/features")" "queue compaction "
out="$(bash "$KIT/install.sh" --features runner 2>&1)"; rc=$?
yes "the runner without the queue is refused" '[ "$rc" = 1 ]'
has "the runner without the queue: says why" "$out" "needs the queue"
yes "a refused install wrote no runner" '[ ! -e "$T/lib/runner.py" ]'
out="$(bash "$KIT/install.sh" --with teleport 2>&1)"; rc=$?
yes "an unknown feature is refused" '[ "$rc" = 1 ]'
out="$(bash "$KIT/install.sh" --features none 2>&1)"; rc=$?
yes "--features none: an empty features file" '[ "$rc" = 0 ] && [ ! -s "$T/features" ]'
bash "$KIT/install.sh" --features queue,compaction >/dev/null 2>&1
eq "--features a,b sets exactly those" "$(tr '\n' ' ' < "$T/features")" "queue compaction "
out="$(bash "$KIT/install.sh" --print-settings 2>&1)"
yes "--print-settings: valid JSON with 13 rules" 'printf "%s" "$out" | python3 -I -c "import json,sys; d=json.load(sys.stdin); sys.exit(0 if len(d[\"permissions\"][\"deny\"]) == 13 else 1)"'

echo "# installs that must not happen, or must not overwrite"
( export HOME="$TMP/home2"; mkdir -p "$HOME/.claude/fleet-kit"; echo keep > "$HOME/.claude/fleet-kit/theirs.txt"
  bash "$KIT/install.sh" > "$TMP/o2" 2>&1; echo $? > "$TMP/rc2" )
eq "a folder the kit did not make is refused" "$(cat "$TMP/rc2")" 1
yes "...and left exactly as it was" '[ "$(ls -A "$TMP/home2/.claude/fleet-kit")" = theirs.txt ]'
( export HOME="$TMP/home3"; mkdir -p "$HOME/.local/bin" "$HOME/fleet"; echo other > "$HOME/.local/bin/fleet"; echo "my rules" > "$HOME/fleet/CLAUDE.md"
  bash "$KIT/install.sh" --owner "Ada L" > "$TMP/o3" 2>&1; echo $? > "$TMP/rc3" )
eq "another fleet command on PATH: install still succeeds" "$(cat "$TMP/rc3")" 0
eq "...and it is not replaced" "$(cat "$TMP/home3/.local/bin/fleet")" "other"
has "...and the output says so" "$(cat "$TMP/o3")" "was not replaced"
eq "an existing rules file is kept" "$(cat "$TMP/home3/fleet/CLAUDE.md")" "my rules"
has "...and the output says so" "$(cat "$TMP/o3")" "was already there"
eq "--owner lands in config.json" "$(HOME="$TMP/home3" python3 -I "$TMP/home3/.claude/fleet-kit/lib/conf.py" owner)" "Ada L"
( export HOME="$TMP/home4"; mkdir -p "$HOME"; bash "$KIT/install.sh" --owner "ada" --no-link > "$TMP/o4" 2>&1; echo $? > "$TMP/rc4" )
yes "--owner fills the rules, capitalised where a sentence starts" 'grep -q "Ada edits it" "$TMP/home4/fleet/CLAUDE.md" && grep -q "work for the same person, ada" "$TMP/home4/fleet/CLAUDE.md"'
yes "--no-link makes no link" '[ ! -e "$TMP/home4/.local/bin/fleet" ]'
( export HOME="$TMP/home5"; mkdir -p "$HOME"; bash "$KIT/install.sh" --owner "$(printf 'a\tb')" > "$TMP/o5" 2>&1; echo $? > "$TMP/rc5" )
yes "an owner with a tab is refused before anything is written" '[ "$(cat "$TMP/rc5")" = 1 ] && [ ! -e "$TMP/home5/.claude/fleet-kit" ]'

echo "# launcher: nothing running yet"
out="$("$FL" list 2>&1)"; rc=$?
eq "list: exit 0" "$rc" 0
eq "list: three members, none started" "$(printf '%s\n' "$out" | grep -c 'not started')" 3
out="$("$FL" api --print 2>&1)"; rc=$?
eq "--print: exit 0" "$rc" 0
has "--print: the whole launch line" "$out" "claude --bg --name API Team --model opus --effort high --add-dir $HOME/code/api --plugin-dir $T/mod"
has "--print: a missing folder is named and left out" "$out" "$HOME/code/missing is on the roster line but is not a folder"
has "--print: fresh, in the member's home" "$out" "fresh in $HOME/fleet/api"
yes "--print: creates nothing" '[ ! -d "$HOME/fleet/api" ] && [ "$(calls bg)" = 0 ]'
out="$("$FL" lead --print --append-system-prompt hello 2>&1)"
has "extra arguments pass through to claude" "$out" "--plugin-dir $T/mod --append-system-prompt hello"
out="$(FAKE_VERSION=2.1.200 "$FL" lead --print 2>&1)"
lacks "an old Claude Code: launched without the mod" "$out" "--plugin-dir"
has "an old Claude Code: and says so" "$out" "older than 2.1.287"
python3 -I -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["permission_mode"]=sys.argv[2]; json.dump(d, open(p,"w"))' "$T/config.json" auto
has "permission_mode from config is passed" "$("$FL" lead --print 2>&1)" "--name Lead --permission-mode auto"
python3 -I -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["permission_mode"]=sys.argv[2]; json.dump(d, open(p,"w"))' "$T/config.json" bypassPermissions
out="$("$FL" lead --print 2>&1)"
lacks "bypassPermissions is never passed by the launcher" "$out" "--permission-mode"
has "...and it says so" "$out" "left out"
python3 -I -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["permission_mode"]=""; json.dump(d, open(p,"w"))' "$T/config.json"
out="$("$FL" nope 2>&1)"; rc=$?
yes "an unknown key: exit 2, members listed" '[ "$rc" = 2 ] && case "$out" in *"members: lead api web"*) true ;; *) false ;; esac'
out="$(FAKE_AGENTS=fail "$FL" list 2>&1)"; rc=$?
yes "the daemon not answering: exit 1, nothing decided" '[ "$rc" = 1 ] && case "$out" in *"Not acting"*) true ;; *) false ;; esac'
out="$(FAKE_AGENTS=junk "$FL" up 2>&1)"; rc=$?
yes "an unreadable list: exit 1, nothing started" '[ "$rc" = 1 ] && [ "$(calls bg)" = 0 ]'
out="$("$FL" api --restart 2>&1)"; rc=$?
yes "--restart of a member that is not up is refused" '[ "$rc" = 1 ] && case "$out" in *"not up"*) true ;; *) false ;; esac'

echo "# launcher: start, list, stop, wake"
out="$("$FL" api 2>&1)"; rc=$?
eq "start: exit 0" "$rc" 0
has "start: says the id" "$out" "started API Team in the background: id a0000001"
eq "start: one launch, from the member's home" "$(grep '^bg' "$FAKE/calls.log" | cut -f2)" "$HOME/fleet/api"
yes "start: the home gets its own CLAUDE.md" 'grep -q "You are \*\*API Team\*\* (roster key \`api\`)" "$HOME/fleet/api/CLAUDE.md"'
out="$("$FL" list 2>&1)"
yes "list: api is up with its id" 'printf "%s\n" "$out" | grep -q "^api  *API Team  *up  *a0000001"'
out="$("$FL" api 2>&1)"; rc=$?
yes "a member that is up is not started twice" '[ "$rc" = 0 ] && [ "$(calls bg)" = 1 ] && case "$out" in *"is up and reachable"*) true ;; *) false ;; esac'
yes "the registry names its transcript and launch folder" 'awk -F"\t" -v h="$HOME/fleet/api" "\$1==\"api\" && \$2 ~ /a0000001-.*\\.jsonl\$/ && \$4==h {f=1} END{exit !f}" "$T/sessions.tsv"'
out="$("$FL" up 2>&1)"; rc=$?
eq "up: exit 0" "$rc" 0
has "up: starts the two that were down" "$out" "started: lead web"
has "up: leaves the one that was up" "$out" "already up: api"
eq "up: three launches in all" "$(calls bg)" 3
out="$("$FL" lead --here 2>&1)"
has "--here on a member that is up: nothing to do" "$out" "is up and reachable"
sid_api="$(fk sid "API Team")"
out="$(CLAUDE_CODE_SESSION_ID="$sid_api" "$FL" down api 2>&1)"
has "down: a session does not stop itself" "$out" "SKIPPED"
out="$("$FL" down api 2>&1)"; rc=$?
has "down: stops through the daemon and checks" "$out" "claude stop a0000001 ... stopped"
out="$("$FL" list 2>&1)"
yes "list: a member with no process is asleep, not up" 'printf "%s\n" "$out" | grep -q "^api  *API Team  *asleep"'
out="$(FAKE_STOP=stuck "$FL" down lead 2>&1)"
has "down: a process that does not go is reported" "$out" "STILL RUNNING"
out="$("$FL" api --print 2>&1)"
has "a stopped member resumes its own transcript" "$out" "resume $sid_api.jsonl from $HOME/fleet/api"
has "...with --resume and today's flags" "$out" "claude --bg --resume $HOME/.claude/projects/-fake/$sid_api.jsonl --name API Team --model opus"
out="$("$FL" wake api --dry-run 2>&1)"
has "wake --dry-run: says what it would do" "$out" "would respawn job a0000001 in place"
out="$("$FL" wake api 2>&1)"; rc=$?
yes "wake: respawned in place, same id, no new launch" '[ "$rc" = 0 ] && [ "$(calls bg)" = 3 ] && [ "$(calls respawn)" = 1 ] && case "$out" in *"respawned job a0000001 in place"*) true ;; *) false ;; esac'
out="$("$FL" wake api 2>&1)"
has "wake: a member that is up is left alone" "$out" "already up, nothing to do"
out="$("$FL" wake nope 2>&1)"; rc=$?
yes "wake: a stranger is refused, exit 3" '[ "$rc" = 3 ]'
printf 'docs\tDocs\t-\t-\t-\t-\n' >> "$T/roster.tsv"
out="$("$FL" wake docs 2>&1)"; rc=$?
yes "wake: never starts a new conversation" '[ "$rc" = 3 ] && [ "$(calls bg)" = 3 ] && case "$out" in *"would start a NEW session"*) true ;; *) false ;; esac'
sid_web="$(fk sid "Web")"; "$FL" down web >/dev/null 2>&1; fk forget "${sid_web:0:8}"
out="$("$FL" wake web 2>&1)"; rc=$?
yes "wake: with no job record left, resumes by its transcript" '[ "$rc" = 0 ] && [ "$(calls bg)" = 4 ] && grep "^bg" "$FAKE/calls.log" | tail -1 | grep -q -- "--resume"'

echo "# launcher: restart and relaunch"
sid_api="$(fk sid "API Team")"
out="$("$FL" api --restart --print 2>&1)"; rc=$?
yes "--restart --print: shows the respawn, does nothing" '[ "$rc" = 0 ] && [ "$(calls respawn)" = 1 ] && case "$out" in *"claude respawn a0000001"*) true ;; *) false ;; esac'
out="$("$FL" api --restart 2>&1)"; rc=$?
yes "--restart of an idle member: in place" '[ "$rc" = 0 ] && [ "$(calls respawn)" = 2 ] && case "$out" in *"restarted API Team: id a0000001"*) true ;; *) false ;; esac'
fk tempo a0000001 active
out="$("$FL" api --restart 2>&1)"; rc=$?
yes "--restart of a member mid-turn is refused" '[ "$rc" = 1 ] && [ "$(calls respawn)" = 2 ] && case "$out" in *"mid-turn"*) true ;; *) false ;; esac'
fk tempo a0000001 idle "" local_agent,artifact_watch
out="$("$FL" api --restart 2>&1)"; rc=$?
yes "--restart with work in flight is refused" '[ "$rc" = 1 ] && [ "$(calls respawn)" = 2 ] && case "$out" in *"work in flight (local_agent)"*) true ;; *) false ;; esac'
fk tempo a0000001 idle "" local_bash
out="$("$FL" api --restart 2>&1)"; rc=$?
yes "--restart: a background command the daemon still counts, with no shell left under the session, is not waited for" '[ "$rc" = 0 ] && [ "$(calls respawn)" = 3 ]'
fk tempo a0000001 blocked "answer the question"
out="$("$FL" api --restart 2>&1)"; rc=$?
yes "--restart when its last message asked something: goes ahead" '[ "$rc" = 0 ] && [ "$(calls respawn)" = 4 ]'
printf '%s\n' '{"timestamp":"2026-01-01T00:00:00Z","message":{"content":[{"type":"tool_use","id":"t1"}]}}' >> "$HOME/.claude/projects/-fake/$sid_api.jsonl"
out="$("$FL" api --restart 2>&1)"; rc=$?
yes "--restart with a tool call waiting on you is refused" '[ "$rc" = 1 ] && [ "$(calls respawn)" = 4 ] && case "$out" in *"a tool call is waiting on you"*) true ;; *) false ;; esac'
out="$(CLAUDE_CODE_SESSION_ID="$sid_api" "$FL" api --restart 2>&1)"; rc=$?
yes "a session cannot restart itself" '[ "$rc" = 1 ] && case "$out" in *"is the session running this command"*) true ;; *) false ;; esac'
fk tempo a0000001 idle
# a session that has had no turn since it was resumed has no file under its own id
mv "$HOME/.claude/projects/-fake/$sid_api.jsonl" "$TMP/held.jsonl"; n_re="$(calls respawn)"
out="$("$FL" api --restart 2>&1)"; rc=$?
yes "--restart before the first turn is refused: it would come back empty" '[ "$rc" = 1 ] && [ "$(calls respawn)" = "$n_re" ] && case "$out" in *"no turn since it was started"*"--relaunch"*) true ;; *) false ;; esac'
out="$("$FL" api --restart --print 2>&1)"; rc=$?
yes "...and --print says the same, not a respawn" '[ "$rc" = 1 ] && case "$out" in *"claude respawn"*) false ;; *"no turn since it was started"*) true ;; *) false ;; esac'
mv "$TMP/held.jsonl" "$HOME/.claude/projects/-fake/$sid_api.jsonl"
out="$("$FL" api --restart 2>&1)"; rc=$?
yes "...and goes ahead once the file is there" '[ "$rc" = 0 ] && [ "$(calls respawn)" = $((n_re + 1)) ]'
out="$("$FL" api --relaunch --print 2>&1)"; rc=$?
yes "--relaunch --print: stops nothing" '[ "$rc" = 0 ] && [ "$(calls stop)" = 3 ]'
n_bg="$(calls bg)"
out="$("$FL" api --relaunch 2>&1)"; rc=$?
yes "--relaunch: stop, then resume with the roster's flags" '[ "$rc" = 0 ] && [ "$(calls bg)" = $((n_bg + 1)) ] && case "$out" in *"stopped."*"resume $sid_api.jsonl"*"started API Team"*) true ;; *) false ;; esac'
has "--relaunch: names the job it replaced" "$out" "The job it replaced (a0000001) is stopped, not removed"
out="$("$FL" list 2>&1)"
yes "list: after a relaunch the member is up once, under its new id" 'printf "%s\n" "$out" | grep "^api " | grep -q " up " && ! printf "%s\n" "$out" | grep "^api " | grep -q a0000001'
out="$(FAKE_STOP=stuck "$FL" lead --relaunch 2>&1)"; rc=$?
yes "--relaunch: a process that will not stop means no duplicate" '[ "$rc" = 1 ] && case "$out" in *"refusing to start a duplicate"*) true ;; *) false ;; esac'
fk dup "Lead"
out="$("$FL" lead 2>&1)"; rc=$?
yes "two sessions under one title: warned, not guessed" '[ "$rc" = 1 ] && case "$out" in *"2 sessions are answering to \"Lead\""*) true ;; *) false ;; esac'
has "list: shows the copies" "$("$FL" list 2>&1)" "2 COPIES"
out="$("$FL" wake lead 2>&1)"; rc=$?
yes "wake: two copies are not touched" '[ "$rc" = 3 ] && case "$out" in *"needs attention"*) true ;; *) false ;; esac'
n_att="$(calls attach)"
printf 'solo\tSolo\t-\t-\t-\t-\n' >> "$T/roster.tsv"
out="$("$FL" solo --here 2>&1)"
yes "--here: starts in the background, then attaches" '[ "$(calls attach)" = $((n_att + 1)) ]'

echo "# queue"
W="$FL waiting"
out="$($W 2>&1)"
has "waiting: empty" "$out" "Waiting on you: 0"
out="$($W add --from api --what "May I delete the old staging bucket?" 2>&1)"
has "add: a question gets an id" "$out" "queued w1:"
mkdir -p "$TMP/work"; printf '#!/bin/bash\nsource "$(dirname "$0")/helper.sh"\necho hi\n' > "$TMP/work/job.sh"; echo 'x=1' > "$TMP/work/helper.sh"; echo 'unrelated' > "$TMP/work/other.sh"
out="$($W add --from api --what "Run the bucket clean-up script" --cmd "bash $TMP/work/job.sh" 2>&1)"
has "add: a script is pinned by sha256" "$out" "pinned $TMP/work/job.sh sha256 $(sha "$TMP/work/job.sh")"
has "add: a helper it names is pinned too" "$out" "pinned helper $TMP/work/helper.sh sha256"
lacks "add: a file it does not name is not" "$out" "other.sh"
out="$($W add --from stranger --what "Run a relative script please" --cmd "bash job.sh" 2>&1)"
has "add: a relative path is queued but not pinned" "$out" "not pinned: job.sh is not an absolute"
has "add: an unknown sender is noted" "$out" "is not a roster key"
eq "--count" "$($W --count)" 3
yes "--json: parses; the pin is a JSON string; day and age are there" '$W --json | python3 -I -c "import json,sys; d=json.load(sys.stdin)[\"decisions\"]; x=[i for i in d if i[\"id\"]==\"w2\"][0]; p=json.loads(x[\"pin\"]); sys.exit(0 if len(d)==3 and len(p)==2 and x[\"day\"] and x[\"age\"] and x[\"state\"]==\"open\" else 1)"'
out="$($W 2>&1)"
has "list: shows the command under its item" "$out" "\$ bash $TMP/work/job.sh"
out="$($W done w1 --note "yes, delete it" 2>&1)"
has "done: closes" "$out" "closed w1"
has "done: twice says so" "$($W done w1 2>&1)" "already closed"
$W done w99 >/dev/null 2>&1; rc=$?
yes "done: an unknown id fails" '[ "$rc" != 0 ]'
eq "--count after a close" "$($W --count)" 2
has "--all: shows what closed in the last day, with its note" "$($W --all 2>&1)" "yes, delete it"
$W add --from api >/dev/null 2>&1; rc=$?
yes "add: --what is required" '[ "$rc" != 0 ]'
$W add --from api --what "short" >/dev/null 2>&1; rc=$?
yes "add: a one-word --what is refused" '[ "$rc" != 0 ] && [ "$($W --count)" = 2 ]'
$W --frobnicate >/dev/null 2>&1; rc=$?
yes "an unknown argument fails" '[ "$rc" != 0 ]'
python3 -I -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["tz"]="Asia/Tokyo"; json.dump(d, open(p,"w"))' "$T/config.json"
has "tz from config is used for shown times" "$($W 2>&1 | head -1)" "JST"
yes "the queue file keeps UTC" 'cut -f2 "$T/state/waiting.tsv" | sed -n 2p | grep -q "Z$"'

echo "# features and switches"
out="$("$FL" feature 2>&1)"
yes "feature: lists the three" 'printf "%s\n" "$out" | grep -q "queue  *on" && printf "%s\n" "$out" | grep -q "runner  *off.*not installed" && printf "%s\n" "$out" | grep -q "compaction  *on.*mode: shadow"'
out="$("$FL" feature on runner 2>&1)"; rc=$?
yes "feature on runner: refused while it is not installed" '[ "$rc" = 1 ] && ! grep -qx runner "$T/features"'
bash "$KIT/install.sh" --with runner >/dev/null 2>&1
"$FL" feature off runner >/dev/null 2>&1
yes "feature off runner: off, code still on disk" '! grep -qx runner "$T/features" && [ -f "$T/lib/runner.py" ]'
out="$("$FL" feature on runner 2>&1)"; rc=$?
yes "feature on runner: on, and says shadow" '[ "$rc" = 0 ] && grep -qx runner "$T/features" && case "$out" in *"starts in shadow"*) true ;; *) false ;; esac'
out="$("$FL" feature off queue 2>&1)"
yes "feature off queue: takes the runner with it" '! grep -qx queue "$T/features" && ! grep -qx runner "$T/features"'
out="$($W 2>&1)"; rc=$?
yes "waiting: refused while the queue is off" '[ "$rc" = 1 ] && case "$out" in *"queue feature is off"*) true ;; *) false ;; esac'
out="$("$FL" feature on runner 2>&1)"; rc=$?
yes "feature on runner: refused without the queue" '[ "$rc" = 1 ]'
"$FL" feature on queue >/dev/null 2>&1
"$FL" feature on teleport >/dev/null 2>&1; rc=$?
yes "feature on <unknown>: refused" '[ "$rc" = 1 ]'
eq "runner mode: shadow when no file" "$("$FL" runner 2>&1 | cut -d' ' -f1,2)" "runner: shadow"
"$FL" runner live >/dev/null 2>&1; eq "runner live: writes the mode file" "$(cat "$T/state/runner-mode")" "live"
"$FL" runner off >/dev/null 2>&1; eq "runner off" "$(cat "$T/state/runner-mode")" "off"
"$FL" runner shadow >/dev/null 2>&1; yes "runner shadow: the file is gone" '[ ! -e "$T/state/runner-mode" ]'
"$FL" runner live extra >/dev/null 2>&1; rc=$?
yes "runner live takes no keys" '[ "$rc" = 1 ] && [ ! -e "$T/state/runner-mode" ]'
"$FL" compaction live >/dev/null 2>&1; eq "compaction live: every session" "$(cat "$T/state/compaction-mode")" "live"
"$FL" compaction live api web >/dev/null 2>&1; eq "compaction live <keys>" "$(cat "$T/state/compaction-mode")" "live api web"
"$FL" compaction live nope >/dev/null 2>&1; rc=$?
yes "compaction live <stranger>: refused, file unchanged" '[ "$rc" = 1 ] && [ "$(cat "$T/state/compaction-mode")" = "live api web" ]'
has "compaction: shows its mode" "$("$FL" compaction 2>&1)" "compaction: live api web"
"$FL" compaction shadow >/dev/null 2>&1; yes "compaction shadow: the file is gone" '[ ! -e "$T/state/compaction-mode" ]'
"$FL" mod off >/dev/null 2>&1; eq "mod off" "$(cat "$T/state/mod-mode")" "off"
has "feature: says when the whole mod is off" "$("$FL" feature 2>&1)" "the mod as a whole is OFF"
"$FL" mod on >/dev/null 2>&1; yes "mod on: the file is gone" '[ ! -e "$T/state/mod-mode" ]'

echo "# doctor"
fk clear
out="$("$FL" doctor 2>&1)"; rc=$?
has "doctor: names the version and place" "$out" "fleet-kit $ver at $T"
has "doctor: Claude Code version read" "$out" "ok    Claude Code 2.1.353"
has "doctor: the daemon answers" "$out" "ok    the daemon answers"
has "doctor: roster line numbers that are not read" "$out" "are not read"
has "doctor: the runner's missing deny rules are counted" "$out" "13 deny rule(s) missing"
mkdir -p "$HOME/.claude"; bash "$KIT/install.sh" --print-settings > "$HOME/.claude/settings.json"
out="$("$FL" doctor 2>&1)"
has "doctor: with the rules in settings, says so" "$out" "ok    runner: every deny rule is in"
python3 -I -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["permissions"]["deny"].pop(); d["env"]={"SECRET":"do-not-print-me"}; json.dump(d, open(p,"w"))' "$HOME/.claude/settings.json"
out="$("$FL" doctor 2>&1)"
has "doctor: one rule short is counted and shown" "$out" "1 deny rule(s) missing"
lacks "doctor: reads the deny list only, never prints other settings" "$out" "do-not-print-me"
has "doctor: folders with no trust recorded are listed" "$out" "no folder trust recorded yet for: $HOME/fleet/lead"
python3 -I -c 'import json,os,sys; h=os.environ["HOME"]; json.dump({"projects": {h+"/fleet": {"hasTrustDialogAccepted": True}, h+"/code/api": {"hasTrustDialogAccepted": True}}, "oauthAccount": {"x": "do-not-print-me-either"}}, open(h+"/.claude.json","w"))'
out="$("$FL" doctor 2>&1)"
lacks "doctor: a trusted parent folder covers the homes under it" "$out" "no folder trust recorded"
lacks "doctor: reads the trust key only" "$out" "do-not-print-me-either"
printf 'twin\tLead\n' >> "$T/roster.tsv"
out="$("$FL" doctor 2>&1)"; rc=$?
yes "doctor: two members with one title is a FAIL, exit 1" '[ "$rc" = 1 ] && case "$out" in *"share a title"*) true ;; *) false ;; esac'
out="$(FAKE_VERSION=2.1.100 "$FL" doctor 2>&1)"
has "doctor: an old Claude Code is a warning" "$out" "older than 2.1.287"

echo "# the AWS login skill"
printf '#!/bin/sh\n[ "$1" = --version ] && { echo "aws-cli/${FAKE_AWS:-2.34.5} Python/3.13.11 Darwin/25.6.0 exe/arm64"; exit 0; }\nexit 64\n' > "$TMP/bin/aws"
printf '#!/bin/sh\nexit 0\n' > "$TMP/bin/open"; chmod 755 "$TMP/bin/aws" "$TMP/bin/open"
out="$("$FL" feature on aws-login 2>&1)"; rc=$?
yes "feature on aws-login: refused while it is not installed" '[ "$rc" = 1 ] && ! grep -qx aws-login "$T/features"'
has "feature: says how to install it" "$("$FL" feature 2>&1)" "not installed: install.sh --with aws-login"
out="$(bash "$KIT/install.sh" --with aws-login 2>&1)"; rc=$?
eq "--with aws-login: exit 0" "$rc" 0
yes "--with aws-login: the skill's source and the copy the mod loads are there" '[ -f "$T/skills/aws-sso-login/SKILL.md" ] && [ -f "$T/mod/skills/aws-sso-login/SKILL.md" ] && [ -f "$T/mod/skills/aws-sso-login/scripts/sso-login.py" ]'
yes "--with aws-login: added to the features" 'grep -qx aws-login "$T/features" && grep -qx queue "$T/features"'
has "--with aws-login: the prerequisites are said" "$out" "AWS CLI 2.22.0 or later"
has "--with aws-login: and the one login by hand" "$out" "one login by hand"
out="$("$FL" doctor 2>&1)"
has "doctor: no profile set is a warning" "$out" "aws-login is not ready"
has "doctor: and says where to set one" "$out" "aws_sso_profile"
mkdir -p "$HOME/.aws"; printf '[sso-session corp]\nsso_start_url = https://example.awsapps.com/start\nsso_region = us-east-1\n\n[profile main-sso]\nsso_session = corp\nsso_account_id = 111122223333\nsso_role_name = Dev\n' > "$HOME/.aws/config"
python3 -I -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["aws_sso_profile"]="main-sso"; json.dump(d, open(p,"w"))' "$T/config.json"
out="$("$FL" doctor 2>&1)"
has "doctor: with a profile set, names it and the CLI version" "$out" "ok    aws-login: main-sso (from aws_sso_profile in ~/.claude/fleet-kit/config.json), AWS CLI 2.34.5"
has "doctor: says what it did not test" "$out" "not tested here: the one login by hand"
out="$(FAKE_AWS=2.11.0 "$FL" doctor 2>&1)"
has "doctor: an AWS CLI that is too old is a warning" "$out" "too old"
has "feature: shows the profile" "$("$FL" feature 2>&1)" "profile: main-sso"
"$FL" feature off aws-login >/dev/null 2>&1
yes "feature off aws-login: the mod's copy goes, the source stays" '[ ! -e "$T/mod/skills/aws-sso-login" ] && [ -d "$T/skills/aws-sso-login" ] && ! grep -qx aws-login "$T/features"'
"$FL" feature on aws-login >/dev/null 2>&1
yes "feature on aws-login: the mod's copy is back" '[ -f "$T/mod/skills/aws-sso-login/SKILL.md" ] && grep -qx aws-login "$T/features"'
bash "$KIT/install.sh" >/dev/null 2>&1
yes "re-install: the skill stays when it was chosen" '[ -f "$T/mod/skills/aws-sso-login/SKILL.md" ] && grep -qx aws-login "$T/features"'
bash "$KIT/install.sh" --without aws-login >/dev/null 2>&1
yes "--without aws-login: both copies are gone" '[ ! -e "$T/skills/aws-sso-login" ] && [ ! -e "$T/mod/skills/aws-sso-login" ] && ! grep -qx aws-login "$T/features"'

echo "# help"
has "--help: the launcher's own" "$("$FL" --help 2>&1)" "fleet <key> --restart"
has "waiting --help" "$($W --help 2>&1)" "fleet waiting add --from"
"$FL" >/dev/null 2>&1; rc=$?
eq "bare fleet: usage, exit 2" "$rc" 2

echo
echo "$pass passed, $fail failed   (throwaway home: $TMP)"
[ "$fail" = 0 ]
