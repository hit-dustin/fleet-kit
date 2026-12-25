#!/usr/bin/env bash
# test-runner.sh — the optional runner (lib/runner.py), exercised in a throwaway HOME.
#
# It installs the kit into a fresh temp folder with the runner, queues harmless lines there (echo, exit 7, sleep,
# a pretend patch) and puts them through the runner in each of its modes. Nothing outside that temp folder is
# written, no session is started, and nothing touches the network.
#
# This script makes the runner execute queued commands, so it is for the person who owns the machine to run,
# not for a session:
#   bash tests/test-runner.sh              about half a minute; one line a check, then the totals; exit 1 on a failure
#   bash tests/test-runner.sh --no-sums    skip the check that the kit's files are the ones this test was written for
set -u
KIT="$(cd "$(dirname "$0")/.." && pwd)"

# The files this test executes, as they were when it was written. A queue pins this script alone; this block
# carries the pin on to what it runs. tools/update-sums.sh rewrites it.
# SUMS-BEGIN
SUMS='
2c77d9eeb4366c9982c1d711eda1d86e64b2aec06b1eed350388063b7c0a8b1a  install.sh
4804d67190213efe1c53e723890bda057516f77e6a32eb698c61d7f7d11f62c7  bin/fleet
384cda88fc04e95fc473d428b4b558b6b93ba4eff6e91ea4acfe4084dd5245bc  lib/runner.py
8221a32d0a4e45aa59627e2e166f1726a4b4490b9450ed40dca352ccc21e1c11  lib/waiting.py
9b6547d867cc1826ed8e6dce04e0f415eaff5f4da401d8209d7f6f63435b9764  lib/roster.sh
ccdf44d85b31200d13bda9a4ca47fc00a6d8f335eebb3ec8b01dea4eb0a3cfb0  lib/conf.py
9464d400cf333eb9860843ccc01225fcbb95dbbc419845ac2ad905c21b26591b  templates/roster.tsv
df9e1c2ef11e8dbdefe50949526c172badfbf90c132a8446345e504e0731c1e4  templates/config.json
7192490d5167acf63524691713d1e9441e036b23d04ef005e341a0a859d799f7  templates/CLAUDE.md
495dbcd5943ecb60dc535dc360072f8545cc5c5489a7f0578d3cfaaccd19d4fa  templates/settings-runner.json
'
# SUMS-END
if [ "${1:-}" != "--no-sums" ]; then
  if [ -z "$SUMS" ] || ! ( cd "$KIT" && printf '%s\n' "$SUMS" | grep . | shasum -a 256 -c - >/dev/null 2>&1 ); then
    echo "test-runner.sh: the kit's files are not the ones this test was written for. Nothing was run."
    echo "  After a change: bash tools/update-sums.sh, then queue this script again. Or pass --no-sums."
    exit 9
  fi
fi

TMP="$(cd "$(mktemp -d)" && pwd -P)" || exit 1
export HOME="$TMP/home"; mkdir -p "$HOME"
unset CLAUDE_CODE_SESSION_ID CLAUDECODE FKR_BUDGET
T="$HOME/.claude/fleet-kit"; FL="$T/bin/fleet"; RUNNER="$T/lib/runner.py"
W="$TMP/work"; P="$TMP/patch"; P2="$TMP/patch2"; P3="$TMP/patch3"; mkdir -p "$W" "$P" "$P2" "$P3" "$TMP/copy"

pass=0; fail=0
ok(){ pass=$((pass+1)); printf 'ok    %s\n' "$1"; }
no(){ fail=$((fail+1)); printf 'FAIL  %s\n' "$1"; [ -z "${2:-}" ] || printf '%s\n' "$2" | head -8 | cut -c1-300 | sed 's/^/        /'; }
has(){ case "$2" in *"$3"*) ok "$1" ;; *) no "$1" "wanted: $3
got: $2" ;; esac; }
lacks(){ case "$2" in *"$3"*) no "$1" "did not want: $3
got: $2" ;; *) ok "$1" ;; esac; }
eq(){ if [ "$2" = "$3" ]; then ok "$1"; else no "$1" "wanted: $3
got: $2"; fi; }
yes(){ if eval "$2"; then ok "$1"; else no "$1" "not true: $2"; fi; }

bash "$KIT/install.sh" --with runner --no-link > "$TMP/install.out" 2>&1 || { echo "install failed:"; cat "$TMP/install.out"; exit 1; }

# J = the runner's JSON answer to one message, as the mod would send it. $2 picks another copy of the runner.
J=""
mod(){ J="$(python3 -I -c 'import json,sys; print(json.dumps({"text": sys.argv[1], "session": "s1234567-test", "cwd": sys.argv[2]}))' "$1" "$W" | python3 -I "${2:-$RUNNER}" 2>"$TMP/mod.err")"; }
f(){ printf '%s' "$J" | python3 -I -c 'import json,sys
try: d = json.loads(sys.stdin.read() or "{}")
except ValueError: d = {}
v = d.get(sys.argv[1], "(no field)")
print("null" if v is None else "true" if v is True else "false" if v is False else v)' "$1"; }
ID=""
add(){ local o   # <what> [command] -> the new item's id in $ID
  if [ $# -gt 1 ]; then o="$("$FL" waiting add --from tester --what "$1" --cmd "$2" 2>&1)"; else o="$("$FL" waiting add --from tester --what "$1" 2>&1)"; fi
  ID="$(printf '%s\n' "$o" | sed -n 's/^queued \(w[0-9]*\):.*/\1/p')"; }
mk(){ printf '#!/bin/bash\n%s\n' "$2" > "$1"; }
lastrow(){ tail -1 "$T/log/runner.log"; }

mk "$W/ok.sh" "echo \"ran ok in \$(pwd -P)\"; : > '$W/ok.marker'"
mk "$W/a.sh" "echo a-ran; : > '$W/a.marker'"
mk "$W/c.sh" "echo c-ran; : > '$W/c.marker'"
mk "$W/fail.sh" "echo about to fail; exit 7"
mk "$W/chg.sh" ": > '$W/chg.marker'"
mk "$W/main.sh" "source '$W/part.sh'; : > '$W/main.marker'"
mk "$W/part.sh" "x=1"
mk "$W/gone.sh" ": > '$W/gone.marker'"
mk "$W/slow.sh" "sleep 30; echo finished-late"
mk "$W/big.sh" "python3 -c 'print(\"x\" * 30000)'"
mk "$W/url.sh" "echo 'see https://user:hunter2@example.com/a/b?token=abc123 for more'"
mk "$P/apply.sh" "case \"\${1:-}\" in --check) echo 'check only: would install' ;; --revert) echo reverted; rm -f '$P/applied' ;; '') echo applied; : > '$P/applied' ;; *) echo \"unknown \$1\"; exit 2 ;; esac"
mk "$P2/apply.sh" "echo applied-with-no-modes; : > '$P2/applied'"
mk "$P3/apply.sh" "case \"\${1:-}\" in --check) echo check ;; --revert) echo revert ;; *) : > '$P3/applied' ;; esac"

echo "# shadow (no mode file), then off"
add "Run the ok script from the work folder" "bash $W/ok.sh"; OK1="$ID"
yes "an item was queued" '[ -n "$OK1" ]'
mod "! $OK1"
eq "shadow: the item resolves" "$(f decision)" queued
eq "shadow: nothing ran" "$(f ran)" false
has "shadow: says what it would run" "$(f note)" "shadow: would run queued $OK1"
yes "shadow: the script did not run" '[ ! -e "$W/ok.marker" ]'
yes "shadow: one log row, mode shadow, not a run" 'lastrow | awk -F"\t" -v w="$OK1" "\$2==\"shadow\" && \$4==\"queued\" && \$5==w && \$6==\"-\" {f=1} END{exit !f}"'
"$FL" runner off >/dev/null
mod "! $OK1"
eq "off: decision off" "$(f decision)" off
yes "off: the script did not run" '[ ! -e "$W/ok.marker" ]'
"$FL" runner live >/dev/null
"$FL" feature off runner >/dev/null
mod "! $OK1"
yes "the feature off beats a live mode" '[ "$(f decision)" = off ] && [ "$(f ran)" = false ] && [ ! -e "$W/ok.marker" ]'
has "the feature off: says how to switch it on" "$(f note)" "fleet feature on runner"
"$FL" feature on runner >/dev/null

echo "# live: one item"
mod "! $OK1"
eq "live: ran" "$(f ran)" true
eq "live: exit 0" "$(f exit)" 0
eq "live: wid" "$(f wid)" "$OK1"
out="$(f output)"
has "live: the output names the item and its command" "$out" "[$OK1] \$ bash $W/ok.sh"
has "live: it ran in the session's folder" "$out" "ran ok in $W"
has "live: the exit is shown" "$out" "[$OK1] exit 0"
has "live: the tally" "$out" "ran 1 of 1"
yes "live: the script really ran" '[ -e "$W/ok.marker" ]'
yes "live: the log has the run with its exit" 'lastrow | awk -F"\t" -v w="$OK1" "\$2==\"live\" && \$5==w && \$6==\"ran\" && \$7==\"0\" {f=1} END{exit !f}"'
yes "live: every log row has 8 fields" 'awk -F"\t" "NF!=8 {bad=1} END{exit bad}" "$T/log/runner.log"'

echo "# what an id cannot reach"
mod "! w999"
yes "an id that is not in the queue is refused" '[ "$(f decision)" = refused ] && [ "$(f ran)" = false ]'
has "...and says so" "$(f note)" "w999 is not in the queue"
"$FL" waiting done "$OK1" --note tested >/dev/null; rm -f "$W/ok.marker"
mod "! $OK1"
yes "a closed item does not run" '[ "$(f decision)" = refused ] && [ ! -e "$W/ok.marker" ]'
has "...and says closed" "$(f note)" "$OK1 is closed"
add "A question that has no command at all"; Q="$ID"
mod "! $Q"
has "an item with no command is refused" "$(f note)" "has no command"
add "Run the script that will be edited" "bash $W/chg.sh"; C="$ID"
echo "# edited after queueing" >> "$W/chg.sh"
mod "! $C"
yes "a script edited after queueing does not run" '[ "$(f decision)" = refused ] && [ ! -e "$W/chg.marker" ]'
has "...and names the file" "$(f note)" "chg.sh changed"
add "Run main, which names a helper beside it" "bash $W/main.sh"; M="$ID"
echo "# edited after queueing" >> "$W/part.sh"
mod "! $M"
yes "a helper edited after queueing stops its script" '[ "$(f decision)" = refused ] && [ ! -e "$W/main.marker" ]'
has "...and names the helper" "$(f note)" "part.sh changed"
add "Run a script by a relative path" "bash rel.sh"
mod "! $ID"
has "a script that was never pinned is refused" "$(f note)" "wasn't pinned"
add "Run the script that will be removed" "bash $W/gone.sh"; G="$ID"; rm -f "$W/gone.sh"
mod "! $G"
has "a pinned script that is gone is refused" "$(f note)" "gone.sh is gone"

echo "# what a message may say"
add "Run script a" "bash $W/a.sh"; A="$ID"
add "Run the failing script" "bash $W/fail.sh"; B="$ID"
add "Run script c" "bash $W/c.sh"; CC="$ID"
mod "! rm -rf $W/nothing-here"
yes "a command is not an id: refused" '[ "$(f decision)" = refused ] && [ "$(f ran)" = false ]'
has "...and says only ids run" "$(f note)" "not a line of queue ids"
mod "! $A; echo hi"
yes "an id with shell after it: refused, nothing ran" '[ "$(f decision)" = refused ] && [ ! -e "$W/a.marker" ]'
mod "$A"
eq "no leading \"! \": ignored" "$(f decision)" ignored
mod "! "
has "nothing after the \"!\": refused" "$(f note)" "nothing to run"
mod "! $A $A"
yes "the same id twice: refused, nothing ran" '[ "$(f decision)" = refused ] && [ ! -e "$W/a.marker" ]'
has "...and says twice" "$(f note)" "asked for twice"
mod "$(printf '! %s\n%s' "$A" "$CC")"
has "a second line without its own \"! \": refused" "$(f note)" "one line of ids only"
yes "...and nothing ran" '[ ! -e "$W/a.marker" ] && [ ! -e "$W/c.marker" ]'

echo "# several items"
mod "! $A $B $CC"
yes "three items: runs in order, stops at the first failure" '[ "$(f ran)" = true ] && [ "$(f exit)" = 7 ] && [ -e "$W/a.marker" ] && [ ! -e "$W/c.marker" ]'
out="$(f output)"
has "...the failing item's exit is shown" "$out" "[$B] exit 7"
has "...and the tally says what did not start" "$out" "ran 2 of 3; stopped at $B (exit 7); not started: $CC"
eq "...wid lists all three" "$(f wid)" "$A,$B,$CC"
rm -f "$W/a.marker"
mod "! $A w999"
yes "one bad id among several: nothing runs at all" '[ "$(f decision)" = refused ] && [ ! -e "$W/a.marker" ]'
has "...and says nothing ran" "$(f note)" "nothing ran"
mod "$(printf '! %s\n! %s' "$A" "$CC")"
yes "two \"! \" lines: both run" '[ "$(f exit)" = 0 ] && [ -e "$W/a.marker" ] && [ -e "$W/c.marker" ]'
rm -f "$W/a.marker" "$W/c.marker"
mod "! fleet run $A"
yes "the terminal's wording is taken too" '[ "$(f ran)" = true ] && [ -e "$W/a.marker" ]'
add "Print one line with echo, no script" "echo inline-ok"; I="$ID"
mod "! $I"
has "a queued line with no script file runs as written" "$(f output)" "inline-ok"

echo "# a patch's dry run and undo"
add "Apply the pretend patch" "bash $P/apply.sh"; PA="$ID"
mod "! $PA --check"
yes "--check: runs the script's own dry run, installs nothing" '[ "$(f ran)" = true ] && [ "$(f exit)" = 0 ] && [ ! -e "$P/applied" ]'
has "--check: the command carries the flag" "$(f output)" "\$ bash $P/apply.sh --check"
has "--check: its output comes back" "$(f output)" "check only: would install"
eq "--check: wid marks the mode" "$(f wid)" "$PA:check"
mod "! $PA --check $A"
yes "a mode with a second id on the line: refused" '[ "$(f decision)" = refused ]'
mod "! $PA"
yes "the patch item itself applies" '[ "$(f exit)" = 0 ] && [ -e "$P/applied" ]'
"$FL" waiting done "$PA" --note applied >/dev/null
mod "! $PA --revert"
yes "--revert: runs on an item closed within a day" '[ "$(f ran)" = true ] && [ ! -e "$P/applied" ]'
mod "! $PA"
has "...while the closed item's own command does not" "$(f note)" "$PA is closed"
mod "! $A --check"
has "--check on a line that is not a patch: refused" "$(f note)" "is not a patch's apply line"
add "Apply the patch that has no modes" "bash $P2/apply.sh"; PB="$ID"
mod "! $PB --check"
yes "--check on a script with no such mode: refused, not installed" '[ "$(f decision)" = refused ] && [ ! -e "$P2/applied" ]'
has "...and says why" "$(f note)" "has no --check mode"
add "Apply the patch that will be edited" "bash $P3/apply.sh"; PC="$ID"
echo "# edited after queueing" >> "$P3/apply.sh"
mod "! $PC --check"
has "--check on a script edited after queueing: refused" "$(f note)" "apply.sh changed"

echo "# the hourly cap"
cp "$T/log/runner.log" "$TMP/runner.log.aside"; : > "$T/log/runner.log"
i=0; while [ $i -lt 19 ]; do printf '%s\tlive\ts1234567\tqueued\tw1\tran\t0\tfiller\n' "$(date -u +%FT%TZ)" >> "$T/log/runner.log"; i=$((i+1)); done
rm -f "$W/a.marker" "$W/c.marker"
mod "! $A $CC"
yes "19 runs in the hour, two more asked: refused, nothing ran" '[ "$(f decision)" = refused ] && [ ! -e "$W/a.marker" ]'
has "...and counts them" "$(f note)" "19 runs in the last hour and this message asks for 2 more (cap 20 an hour)"
mod "! $A"
yes "the 20th run of the hour goes ahead" '[ "$(f ran)" = true ] && [ -e "$W/a.marker" ]'
rm -f "$W/a.marker"
mod "! $A"
yes "the 21st is refused" '[ "$(f decision)" = refused ] && [ ! -e "$W/a.marker" ]'
has "...and says when the hour has room" "$(f note)" "20 runs in the last hour (cap 20): the hour has room at"
out="$(python3 -I "$RUNNER" --term "$A" 2>"$TMP/term.err")"; rc=$?
yes "the terminal form has no hourly cap" '[ "$rc" = 0 ] && [ -e "$W/a.marker" ]'
: > "$T/log/runner.log"

echo "# the time limit (a copy of the runner with a short budget; the installed file ignores the variable)"
cp "$RUNNER" "$TMP/copy/runner.py"
add "Run the slow script" "bash $W/slow.sh"; S="$ID"
rm -f "$W/c.marker"
export FKR_BUDGET=8; t0="$(date +%s)"; mod "! $S $CC" "$TMP/copy/runner.py"; t1="$(date +%s)"; unset FKR_BUDGET
out="$(f output)"
eq "over the limit: no exit code" "$(f exit)" null
has "over the limit: says it was killed" "$out" "still running after 8s; killed"
has "over the limit: the rest is not started" "$out" "not started: $CC"
lacks "over the limit: the script did not finish" "$out" "finished-late"
yes "over the limit: stopped with its children, in about 8 seconds (took $((t1 - t0)))" '[ $((t1 - t0)) -ge 7 ] && [ $((t1 - t0)) -lt 15 ] && [ ! -e "$W/c.marker" ]'
add "Sleep two seconds, then print" "sleep 2; echo slept-ok"; SL="$ID"
export FKR_BUDGET=1; mod "! $SL" "$TMP/copy/runner.py"
yes "a copy with no time left starts nothing" '[ "$(f ran)" = false ]'
has "...and says it is out of time" "$(f note)" "out of time before $SL"
mod "! $SL"; unset FKR_BUDGET
has "the installed runner ignores the variable" "$(f output)" "slept-ok"

echo "# what comes back"
add "Print a line that holds a URL with a password" "bash $W/url.sh"; U="$ID"
mod "! $U"
out="$(f output)"
has "a URL keeps its scheme and host" "$out" "https://example.com/…"
lacks "...and loses its password" "$out" "hunter2"
lacks "...and its query" "$out" "abc123"
add "Echo a URL with a key in it" "echo https://user:pw12345@example.org/x?key=k98765"; UL="$ID"
mod "! $UL"
yes "the log masks a URL in the command too" '! grep -q -e pw12345 -e k98765 "$T/log/runner.log"'
add "Print thirty thousand characters" "bash $W/big.sh"; BG="$ID"
mod "! $BG"
out="$(f output)"
has "long output is cut" "$out" "more chars cut"
yes "...to under 13,000 characters" '[ "${#out}" -lt 13000 ]'
chmod 400 "$T/log/runner.log"; rm -f "$W/a.marker"
mod "! $A"
yes "a run that cannot be logged is not started" '[ "$(f ran)" = false ] && [ ! -e "$W/a.marker" ]'
has "...and says so" "$(f note)" "log cannot be written"
chmod 600 "$T/log/runner.log"

echo "# the terminal form"
rm -f "$W/a.marker"
out="$(python3 -I "$RUNNER" --term "$A" 2>"$TMP/term.err")"; rc=$?
yes "--term: runs, prints the output, exits with the item's code" '[ "$rc" = 0 ] && [ -e "$W/a.marker" ] && case "$out" in *"[$A] exit 0"*) true ;; *) false ;; esac'
python3 -I "$RUNNER" --term "$B" >/dev/null 2>"$TMP/term.err"; rc=$?
eq "--term: a failing item's exit code is the exit code" "$rc" 7
python3 -I "$RUNNER" --term w999 >/dev/null 2>"$TMP/term.err"; rc=$?
yes "--term: a refusal is exit 3, on stderr" '[ "$rc" = 3 ] && grep -q "nothing ran: w999 is not in the queue" "$TMP/term.err"'
python3 -I "$RUNNER" --term >/dev/null 2>"$TMP/term.err"; rc=$?
eq "--term: no ids is exit 2" "$rc" 2
"$FL" runner off >/dev/null; rm -f "$W/a.marker"
python3 -I "$RUNNER" --term "$A" >/dev/null 2>"$TMP/term.err"; rc=$?
yes "--term: the mode file is not read" '[ "$rc" = 0 ] && [ -e "$W/a.marker" ]'
"$FL" runner live >/dev/null; rm -f "$W/a.marker"
CLAUDECODE=1 python3 -I "$RUNNER" --term "$A" >/dev/null 2>"$TMP/term.err"; rc=$?
yes "--term inside a shell Claude Code started: refused, nothing ran" '[ "$rc" = 3 ] && [ ! -e "$W/a.marker" ] && grep -q "started by Claude Code" "$TMP/term.err"'
yes "...and the log says which" 'lastrow | awk -F"\t" "\$2==\"term:cc\" && \$4==\"refused\" {f=1} END{exit !f}"'
out="$("$FL" run "$A" 2>&1)"; rc=$?
yes "the launcher's run reaches the same runner" '[ "$rc" = 0 ] && [ -e "$W/a.marker" ]'
rm -f "$W/a.marker"; "$FL" feature off runner >/dev/null
out="$("$FL" run "$A" 2>&1)"; rc=$?
yes "the launcher's run is refused while the feature is off" '[ "$rc" = 1 ] && [ ! -e "$W/a.marker" ] && case "$out" in *"runner feature is off"*) true ;; *) false ;; esac'
python3 -I "$RUNNER" --term "$A" >/dev/null 2>"$TMP/term.err"; rc=$?
yes "...and so is the runner called directly" '[ "$rc" = 3 ] && [ ! -e "$W/a.marker" ]'
bash "$KIT/install.sh" --without runner --no-link >/dev/null 2>&1
out="$("$FL" run "$A" 2>&1)"; rc=$?
yes "with the runner uninstalled the launcher's run says so" '[ "$rc" = 1 ] && [ ! -e "$T/lib/runner.py" ] && case "$out" in *"not installed"*) true ;; *) false ;; esac'

echo
echo "$pass passed, $fail failed   (throwaway home: $TMP)"
[ "$fail" = 0 ]
