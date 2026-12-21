#!/usr/bin/env bash
# test-aws-login.sh — the AWS SSO login skill's script, against a stand-in `aws` and a stand-in `open`.
# A throwaway HOME; no real AWS call, no real browser, no real login.
#   bash tests/test-aws-login.sh        one line a check, then the totals; exit 1 if any failed
set -u
KIT="$(cd "$(dirname "$0")/.." && pwd)"
S="$KIT/skills/aws-sso-login/scripts/sso-login.py"
TMP="$(cd "$(mktemp -d)" && pwd -P)" || exit 1
export HOME="$TMP/home"; export FAKE="$TMP/fake"; mkdir -p "$HOME/.aws/sso/cache" "$FAKE" "$TMP/bin"
unset AWS_PROFILE AWS_SSO_LOGIN_PROFILE AWS_CONFIG_FILE AWS_DEFAULT_PROFILE
export SSO_POLL=1 SSO_RESCUE_AFTER=2 SSO_DIRECT_TIMEOUT=6 SSO_RECHECK_AFTER=1
export TMPDIR="$TMP/t"; mkdir -p "$TMPDIR"

cat > "$TMP/bin/aws" <<'PY'
#!/usr/bin/env python3
# Stand-in aws. State in $FAKE: usable (profiles that answer sts, one a line), sts-error (what a failing sts
# prints), login (how `sso login` behaves), version. Every call is a line in calls.log.
import datetime, json, os, sys, time
FAKE = os.environ["FAKE"]; HOME = os.environ["HOME"]
def rd(n, d=""):
    try: return open(os.path.join(FAKE, n)).read().strip()
    except OSError: return d
a = sys.argv[1:]
open(os.path.join(FAKE, "calls.log"), "a").write(" ".join(a) + "\n")
if a[:1] == ["--version"]:
    print("aws-cli/%s Python/3.13.11 Darwin/25.6.0 exe/arm64" % rd("version", "2.34.5")); sys.exit(0)
prof = a[a.index("--profile") + 1] if "--profile" in a else ""
if a[:2] == ["sts", "get-caller-identity"]:
    if prof in rd("usable").split():
        print("arn:aws:sts::111122223333:assumed-role/Dev/someone"); sys.exit(0)
    sys.stderr.write("\n" + rd("sts-error", "Error when retrieving token from sso: Token has expired and refresh failed") + "\n"); sys.exit(255)
if a[:2] == ["sso", "login"]:
    mode = rd("login", "auto:1")
    open(os.path.join(FAKE, "login.pid"), "w").write(str(os.getpid()))
    url = ("https://oidc.us-east-1.amazonaws.com/authorize?response_type=code&client_id=abc123"
           "&redirect_uri=http%3A%2F%2F127.0.0.1%3A51234%2Foauth%2Fcallback&state=st4te&code_challenge=ch4llenge")
    def emit():
        print("Attempting to open your default browser.\nIf the browser does not open, open the following URL:\n\n" + url + "\n", flush=True)
    def finish():
        exp = (datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(hours=1)).strftime("%Y-%m-%dT%H:%M:%SZ")
        json.dump({"accessToken": "SECRET-ACCESS-TOKEN", "refreshToken": "SECRET-REFRESH-TOKEN", "clientSecret": "SECRET-CLIENT",
                   "expiresAt": exp}, open(os.path.join(HOME, ".aws/sso/cache", rd("tokenfile", "ours") + ".json"), "w"))
        with open(os.path.join(FAKE, "usable"), "a") as f: f.write("\n" + rd("grants", prof) + "\n")
        print("Successfully logged into Start URL: https://example.awsapps.com/start", flush=True)
    kind, _, n = mode.partition(":")
    if kind == "auto": emit(); time.sleep(float(n or 1)); finish(); sys.exit(0)
    if kind == "linger": emit(); time.sleep(float(n or 1)); finish(); time.sleep(300); sys.exit(0)
    if kind == "needs-open":
        emit()
        for _ in range(600):
            if os.path.exists(os.path.join(FAKE, "opened")): finish(); sys.exit(0)
            time.sleep(0.5)
        sys.exit(1)
    if kind == "block": emit(); time.sleep(300); sys.exit(1)
    if kind == "nourl": time.sleep(300); sys.exit(1)
    if kind == "fail": print("An error occurred (InvalidRequestException): something is wrong with the client", flush=True); sys.exit(255)
sys.stderr.write("stand-in aws: not handled: %s\n" % " ".join(a)); sys.exit(64)
PY
cat > "$TMP/bin/open" <<'SH'
#!/bin/sh
printf '%s\n' "$1" >> "$FAKE/open.log"; : > "$FAKE/opened"
SH
chmod 755 "$TMP/bin/aws" "$TMP/bin/open"
export PATH="$TMP/bin:$PATH"

cat > "$HOME/.aws/config" <<'EOF'
[default]
region = us-east-1

[sso-session corp]
sso_start_url = https://example.awsapps.com/start
sso_region = us-east-1

[profile main-sso]
sso_session = corp
sso_account_id = 111122223333
sso_role_name = Dev
s3 =
    max_concurrent_requests = 10

[profile work]
role_arn = arn:aws:iam::444455556666:role/Deploy
source_profile = main-sso

[profile other-acct]
sso_session = corp
sso_account_id = 999999999999
sso_role_name = Dev

[profile keys]
aws_access_key_id = AKIDEXAMPLE

[profile legacy]
sso_start_url = https://example.awsapps.com/start
sso_account_id = 111122223333
sso_role_name = Dev
EOF

pass=0; fail=0
ok(){ pass=$((pass+1)); printf 'ok    %s\n' "$1"; }
no(){ fail=$((fail+1)); printf 'FAIL  %s\n' "$1"; [ -z "${2:-}" ] || printf '%s\n' "$2" | head -14 | sed 's/^/        /'; }
has(){ case "$2" in *"$3"*) ok "$1" ;; *) no "$1" "wanted: $3
got: $2" ;; esac; }
lacks(){ case "$2" in *"$3"*) no "$1" "did not want: $3
got: $2" ;; *) ok "$1" ;; esac; }
eq(){ if [ "$2" = "$3" ]; then ok "$1"; else no "$1" "wanted: $3
got: $2"; fi; }
yes(){ if eval "$2"; then ok "$1"; else no "$1" "not true: $2
out: ${out:-}"; fi; }
run(){ out="$(python3 -I "$S" "$@" 2>&1)"; rc=$?; ALL="$ALL
$out"; }
ALL=""
reset(){ rm -f "${FAKE:?}"/* "${HOME:?}/.aws/sso/cache"/*; }       # a fresh stand-in: nothing usable, no token, no calls
logins(){ local n; n="$(grep -c '^sso login' "$FAKE/calls.log" 2>/dev/null)"; echo "${n:-0}"; }
opens(){ local n; n="$(grep -c . "$FAKE/open.log" 2>/dev/null)"; echo "${n:-0}"; }
gone(){ ! kill -0 "$(cat "$FAKE/login.pid" 2>/dev/null)" 2>/dev/null; }

echo "# check"
reset; echo main-sso > "$FAKE/usable"
run main-sso --check
yes "--check on a usable profile: exit 0, says so" '[ "$rc" = 0 ] && case "$out" in *"usable    yes"*"arn:aws:sts::111122223333"*) true ;; *) false ;; esac'
yes "--check never logs in" '[ "$(logins)" = 0 ]'
has "--check: no token is reported as none" "$out" "token     none"
reset
run main-sso --check
yes "--check on a lapsed profile: exit 2, with what sts said" '[ "$rc" = 2 ] && case "$out" in *"usable    NO"*"Token has expired and refresh failed"*) true ;; *) false ;; esac'
yes "...and still no login" '[ "$(logins)" = 0 ]'

echo "# the default mode"
reset; echo main-sso > "$FAKE/usable"
run main-sso
yes "usable already: exit 0 and no login is started" '[ "$rc" = 0 ] && [ "$(logins)" = 0 ]'
reset; echo "auto:0.2" > "$FAKE/login"
run main-sso
yes "lapsed: logs in unattended, exit 0" '[ "$rc" = 0 ] && [ "$(logins)" = 1 ] && case "$out" in *"DIRECT LOGIN OK"*"usable    yes"*) true ;; *) false ;; esac'
yes "...with --profile and the name, nothing else" 'grep -qx "sso login --profile main-sso" "$FAKE/calls.log"'
yes "...a quick login opens no second tab" '[ "$(opens)" = 0 ]'
has "...and the token line shows a refresh token" "$out" "refresh token: yes"
yes "...and the CLI's output file is removed after a login that worked" '[ -z "$(ls "$TMPDIR")" ]'
lacks "...never a device code" "$(cat "$FAKE/calls.log")" "device"

echo "# the rescue"
reset; echo "needs-open" > "$FAKE/login"
run main-sso
yes "a CLI that brings up no tab: the URL is opened once and the login completes" '[ "$rc" = 0 ] && [ "$(opens)" = 1 ]'
yes "...what was opened is the CLI's authorize URL" 'grep -q "^https://oidc.us-east-1.amazonaws.com/authorize?" "$FAKE/open.log"'
has "...and the output says it opened it" "$out" "opening the CLI's authorize URL once"
reset; echo "linger:1" > "$FAKE/login"
run main-sso
yes "a CLI that logs in but does not exit: seen by its token, then stopped" '[ "$rc" = 0 ] && gone && case "$out" in *"new token in the cache"*) true ;; *) false ;; esac'

echo "# when a person is needed, and when not"
reset; echo "block" > "$FAKE/login"
t0="$(date +%s)"; run main-sso --direct; t1="$(date +%s)"
yes "a tab opened and no answer: exit 6 inside the bounded wait (took $((t1 - t0))s)" '[ "$rc" = 6 ] && [ $((t1 - t0)) -lt 20 ] && [ "$(opens)" = 1 ]'
has "...says it is a real sign-in requirement" "$out" "A tab was opened (at 2s) and still nothing came back"
has "...and prints the line for the person" "$out" "    aws sso login --profile main-sso"
yes "...and the waiting CLI was stopped" 'gone'
reset; echo "block" > "$FAKE/login"
SSO_RESCUE_AFTER=99 run main-sso --direct --timeout 3
yes "no tab opened by the script: exit 6, and it says that is not evidence" '[ "$rc" = 6 ] && [ "$(opens)" = 0 ] && case "$out" in *"NOT evidence that a person is needed"*) true ;; *) false ;; esac'
reset; echo "nourl" > "$FAKE/login"
run main-sso --direct --timeout 3
yes "no authorize URL at all: exit 6, points at the network and the profile" '[ "$rc" = 6 ] && [ "$(opens)" = 0 ] && case "$out" in *"gave no authorize URL at all"*) true ;; *) false ;; esac'
reset; echo "fail" > "$FAKE/login"
run main-sso
yes "the CLI exits with an error: checked once more, then the person's line, exit 6" '[ "$rc" = 6 ] && case "$out" in *"exited (code 255)"*"checking once more"*"aws sso login --profile main-sso"*) true ;; *) false ;; esac'
has "...with what the CLI said" "$out" "InvalidRequestException"
reset; echo "block" > "$FAKE/login"
run main-sso
yes "the default mode ends on the person's line after its last check" '[ "$rc" = 6 ] && case "$out" in *"checking once more in 1s"*"A person is needed for this one"*"Do not start a device-code login"*) true ;; *) false ;; esac'
reset; echo "Could not connect to the endpoint URL: \"https://sts.us-east-1.amazonaws.com/\"" > "$FAKE/sts-error"
run main-sso
yes "a network error is not treated as an expired login: exit 1, nothing started" '[ "$rc" = 1 ] && [ "$(logins)" = 0 ] && case "$out" in *"network problem"*) true ;; *) false ;; esac'
reset; echo "2.15.30" > "$FAKE/version"
run main-sso
yes "an AWS CLI before 2.22.0: no login is started, exit 6 with the reason" '[ "$rc" = 6 ] && [ "$(logins)" = 0 ] && case "$out" in *"2.15.30 is too old"*) true ;; *) false ;; esac'

echo "# which profile"
reset; echo "auto:1" > "$FAKE/login"; echo "work main-sso" > "$FAKE/grants"
run work
yes "a role profile: the login goes to the profile it signs in through" '[ "$rc" = 0 ] && grep -qx "sso login --profile main-sso" "$FAKE/calls.log"'
has "...and the output says so" "$out" "profile work (signs in through main-sso)"
yes "...while the check is made on the profile that was named" 'grep -q "^sts get-caller-identity --profile work " "$FAKE/calls.log"'
reset; echo "main-sso" > "$FAKE/usable"
run work --check
yes "the source answering from its cache does not hide a role profile that fails" '[ "$rc" = 2 ]'
reset
run keys --check
yes "a profile with static keys is refused, exit 1" '[ "$rc" = 1 ] && case "$out" in *"does not sign in through IAM Identity Center"*) true ;; *) false ;; esac'
run nope --check
yes "a profile that is not in the config is refused" '[ "$rc" = 1 ] && case "$out" in *"there is no profile"*) true ;; *) false ;; esac'
run --check
yes "no profile anywhere: exit 1, says where to set one" '[ "$rc" = 1 ] && case "$out" in *"aws_sso_profile"*) true ;; *) false ;; esac'
run -- --profile
yes "a name that starts with a dash is refused" '[ "$rc" = 1 ]'
run main-sso work
yes "two profiles at once are refused" '[ "$rc" = 1 ]'
mkdir -p "$HOME/.claude/fleet-kit"; echo '{"aws_sso_profile": "legacy"}' > "$HOME/.claude/fleet-kit/config.json"
echo legacy > "$FAKE/usable"
run --check
yes "the kit's config names the default profile (an older start-URL profile works too)" '[ "$rc" = 0 ] && case "$out" in *"profile legacy"*) true ;; *) false ;; esac'
echo main-sso >> "$FAKE/usable"
AWS_SSO_LOGIN_PROFILE=main-sso run --check
has "the environment variable comes first" "$out" "profile main-sso"
echo other-acct >> "$FAKE/usable"
run other-acct --check
has "an identity in another account than the profile names is flagged" "$out" "WARN      that identity is not in account 999999999999"
run main-sso --explain
yes "--explain: profile, CLI version and browser, nothing sent to AWS" '[ "$rc" = 0 ] && case "$out" in *"profile     main-sso (from the command line)"*"aws cli     2.34.5"*"browser     \`open\` is available"*) true ;; *) false ;; esac'
echo "2.10.0" > "$FAKE/version"
run main-sso --explain
yes "--explain: an old CLI is exit 1 and named" '[ "$rc" = 1 ] && case "$out" in *"too old"*) true ;; *) false ;; esac'
reset
run main-sso --human
yes "--human: the line, and no aws call at all" '[ "$rc" = 0 ] && [ ! -e "$FAKE/calls.log" ] && case "$out" in *"    aws sso login --profile main-sso"*) true ;; *) false ;; esac'

echo "# the token cache"
reset; echo "auto:1" > "$FAKE/login"
far="$(python3 -I -c 'import datetime; print((datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(hours=8)).strftime("%Y-%m-%dT%H:%M:%SZ"))')"
printf '{"accessToken": "SECRET-OTHER", "expiresAt": "%s"}\n' "$far" > "$HOME/.aws/sso/cache/another-session.json"
printf '{"clientId": "x", "clientSecret": "SECRET-REG", "expiresAt": "2030-01-01T00:00:00Z"}\n' > "$HOME/.aws/sso/cache/registration.json"
run main-sso
yes "another session's later token does not hide the new one" '[ "$rc" = 0 ] && case "$out" in *"new token in the cache"*) true ;; *) false ;; esac'
reset; echo "auto:1" > "$FAKE/login"; python3 -I -c 'import hashlib; print(hashlib.sha1(b"corp").hexdigest())' > "$FAKE/tokenfile"
run main-sso
has "this session's own token file is recognised by its name" "$out" "this session's token: expires in 5"
reset; echo main-sso > "$FAKE/usable"
printf '{"accessToken": "SECRET-OLD", "expiresAt": "2020-01-01T00:00:00Z"}\n' > "$HOME/.aws/sso/cache/old.json"
run main-sso --check
yes "an expired token beside a working profile: still usable, the token is a hint" '[ "$rc" = 0 ] && case "$out" in *"expired "*"A hint only"*) true ;; *) false ;; esac'
lacks "no token, refresh token or client secret was printed in any run" "$ALL" "SECRET-"
lacks "no authorize URL was printed in any run" "$ALL" "code_challenge"

echo
echo "$pass passed, $fail failed   (throwaway home: $TMP)"
[ "$fail" = 0 ]
