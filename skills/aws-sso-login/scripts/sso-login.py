#!/usr/bin/env python3
"""sso-login.py -- check an AWS IAM Identity Center (SSO) profile, and renew its login when it has lapsed.

  sso-login.py [<profile>] [--check | --direct | --human | --explain] [--timeout SECS]

  <profile>   the AWS CLI profile your commands use. It may sign in through IAM Identity Center itself, or be a
              role profile whose source_profile does: the login then goes to that source. Without one:
              $AWS_SSO_LOGIN_PROFILE, then "aws_sso_profile" in ~/.claude/fleet-kit/config.json, then $AWS_PROFILE.
  (default)   check; if the profile cannot get credentials, log in directly; if that gets no answer, check again
              after a minute; then print the line a person runs, and exit 6. Allow about three minutes.
  --check     can the profile get credentials right now? Never logs in.
  --direct    plain `aws sso login`, with a bounded wait. Unattended while a browser on this machine is signed in.
  --human     print the line a person runs. Nothing is executed.
  --explain   which profile would be used and what this machine is missing. No network, no login.

Exit codes: 0 usable; 2 login required (--check); 6 a person is needed; 1 usage, configuration or network.

It never starts a device-code login, and it prints no access token, refresh token or client secret: from the token
cache it reads when each token expires and whether a refresh token is there, and nothing else.

Knobs (seconds): SSO_DIRECT_TIMEOUT (90) how long --direct waits; SSO_RESCUE_AFTER (15) when it opens the
authorize URL itself if no answer has come; SSO_RECHECK_AFTER (60) the pause before the last check; SSO_POLL (3).
"""
import configparser, datetime, hashlib, json, os, re, shutil, subprocess, sys, tempfile, time

HOME = os.path.expanduser("~")
CACHE = os.path.join(HOME, ".aws/sso/cache")
MIN_CLI = (2, 22, 0)            # the first AWS CLI whose `aws sso login` uses the browser redirect by default
AUTHORIZE = re.compile(r"https://oidc\.[a-z0-9-]+\.amazonaws\.com(?:\.cn)?/authorize\?\S+")
PROFILE_OK = re.compile(r"^[A-Za-z0-9_][A-Za-z0-9_.:/@+=-]{0,127}$")
OFFLINE = ("could not connect to the endpoint", "connect timeout", "connection was closed", "name or service not known",
           "nodename nor servname", "network is unreachable", "failed to establish a new connection", "read timeout")


def knob(name, default):
    try: return max(1, int(os.environ.get(name, default)))
    except ValueError: return default


def say(s=""): print(s, flush=True)
def die(s): sys.stderr.write("sso-login: %s\n" % s); sys.exit(1)


# ---------------------------------------------------------------------------------------------- the profile
def aws_config():
    path = os.environ.get("AWS_CONFIG_FILE") or os.path.join(HOME, ".aws/config")
    cp = configparser.RawConfigParser(strict=False, allow_no_value=True)
    try:
        with open(path) as f: cp.read_file(f)
    except (OSError, configparser.Error):
        return None, path
    return cp, path


def section(cp, profile):
    for name in (("default",) if profile == "default" else ("profile " + profile, profile)):
        if cp.has_section(name): return dict(cp.items(name))
    return None


def resolve(cp, profile):
    """The profile that signs in through IAM Identity Center: the one given, or the first such source_profile
    above it. -> (login profile, its section) or (None, the reason)."""
    seen, p = [], profile
    while p and p not in seen and len(seen) < 6:
        seen.append(p)
        s = section(cp, p)
        if s is None: return None, "there is no profile '%s' in the AWS config" % p
        if (s.get("sso_session") or s.get("sso_start_url")): return p, s
        p = (s.get("source_profile") or "").strip()
    return None, ("profile '%s' does not sign in through IAM Identity Center: neither it nor a source_profile above it "
                  "has sso_session or sso_start_url. This script is for `aws configure sso` profiles only" % profile)


def default_profile():
    v = os.environ.get("AWS_SSO_LOGIN_PROFILE", "").strip()
    if v: return v, "$AWS_SSO_LOGIN_PROFILE"
    try:
        with open(os.path.join(HOME, ".claude/fleet-kit/config.json")) as f: d = json.load(f)
        v = d.get("aws_sso_profile") if isinstance(d, dict) else ""
        if isinstance(v, str) and v.strip(): return v.strip(), "aws_sso_profile in ~/.claude/fleet-kit/config.json"
    except (OSError, ValueError):
        pass
    v = os.environ.get("AWS_PROFILE", "").strip()
    if v: return v, "$AWS_PROFILE"
    return "", ""


def cli_version():
    try: out = subprocess.run(["aws", "--version"], capture_output=True, text=True, timeout=20)
    except (OSError, subprocess.SubprocessError): return None
    m = re.search(r"aws-cli/(\d+)\.(\d+)\.(\d+)", (out.stdout or "") + (out.stderr or ""))
    return tuple(int(x) for x in m.groups()) if m else None


def opener():
    if sys.platform == "darwin" and shutil.which("open"): return "open"
    return "xdg-open" if shutil.which("xdg-open") else ""


# ---------------------------------------------------------------------------------------------- liveness
def probe(profile):
    """The one question that counts: can this profile get credentials now? -> (yes, the ARN or what sts said)."""
    env = dict(os.environ, AWS_MAX_ATTEMPTS="1")
    try:
        r = subprocess.run(["aws", "sts", "get-caller-identity", "--profile", profile, "--cli-connect-timeout", "5",
                            "--cli-read-timeout", "10", "--query", "Arn", "--output", "text"],
                           capture_output=True, text=True, timeout=45, env=env, stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        return False, "sts get-caller-identity gave no answer in 45 s (read timeout)"
    except OSError as e:
        return False, "could not run aws (%s)" % type(e).__name__
    if r.returncode == 0 and (r.stdout or "").strip().startswith("arn:"): return True, r.stdout.strip()
    return False, " ".join(((r.stderr or "") + " " + (r.stdout or "")).split())[:300] or "exit %d" % r.returncode


def offline(err): return any(w in err.lower() for w in OFFLINE)


# ---------------------------------------------------------------------------------------------- the token cache
def epoch(s):
    s = str(s or "").strip().replace("UTC", "Z")
    m = re.match(r"^(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d)", s)
    if not m: return 0
    try: t = datetime.datetime(*[int(x) for x in m.groups()], tzinfo=datetime.timezone.utc)
    except ValueError: return 0
    off = re.search(r"([+-])(\d\d):?(\d\d)$", s)
    if off: t -= datetime.timedelta(hours=int(off.group(2)), minutes=int(off.group(3))) * (1 if off.group(1) == "+" else -1)
    return int(t.timestamp())


def tokens():
    """{file name: (expiry as an epoch, has a refresh token)} for the cache files that hold an access token. A file
    with only a client id and secret is a client registration, not a token, and is left out. No value is kept."""
    out = {}
    try: names = sorted(os.listdir(CACHE))
    except OSError: return out
    for n in names:
        if not n.endswith(".json"): continue
        try:
            with open(os.path.join(CACHE, n)) as f: d = json.load(f)
        except (OSError, ValueError):
            continue
        if isinstance(d, dict) and "accessToken" in d: out[n] = (epoch(d.get("expiresAt")), "refreshToken" in d)
    return out


def advanced(base, now):
    """True when some token is new, or expires later than it did at the baseline: a login has written the cache."""
    return any(n not in base or now[n][0] > base[n][0] for n in now)


def own_token(sec, toks):
    """This sign-in session's token file, by the name the AWS CLI gives it, if it is there; else the newest one."""
    key = (sec.get("sso_session") or sec.get("sso_start_url") or "").strip()
    name = hashlib.sha1(key.encode()).hexdigest() + ".json" if key else ""
    if name in toks: return toks[name], "this session's token"
    if not toks: return None, ""
    return max(toks.values()), "newest token in the cache"


def mins(m): return "%dm ago" % -m if m < 0 else "%dm" % m if m < 60 else "%dh%02dm" % (m // 60, m % 60)


def report(profile, login, sec, ok, said):
    say("aws-sso-login: profile %s%s" % (profile, "" if login == profile else " (signs in through %s)" % login))
    if ok:
        say("  usable    yes: it can get credentials now. No login needed.")
        say("  identity  %s" % said)
        acct = (sec.get("sso_account_id") or "").strip()
        if login == profile and acct and (":%s:" % acct) not in said:
            say("  WARN      that identity is not in account %s, which the profile names" % acct)
    else:
        say("  usable    NO: a login is required.")
        say("  sts said  %s" % said)
    tok, which = own_token(sec, tokens())
    if tok is None: say("  token     none in ~/.aws/sso/cache")
    else:
        left = (tok[0] - int(time.time())) // 60
        say("  token     %s: %s, refresh token: %s. A hint only: the line above is the test."
            % (which, "expires in " + mins(left) if left > 0 else "expired " + mins(left), "yes" if tok[1] else "no"))


def human(login):
    say("A person is needed for this one. Nothing was run. They type, in their own terminal:")
    say("")
    say("    aws sso login --profile %s" % login)
    say("")
    say("(In a Claude Code session they can type it with a leading \"!\".) Their browser opens; they sign in, pass")
    say("MFA if asked, and the first time click Allow. After that this script renews the login without them for as")
    say("long as that browser sign-in lasts.")
    say("Do not start a device-code login (--use-device-code) on your own: it replaces the client registration the")
    say("unattended path relies on, and the next login then stops at a consent page until a person clicks again.")


# ---------------------------------------------------------------------------------------------- the direct login
def stop(p):
    if p.poll() is not None: return
    try:
        p.terminate()
        try: p.wait(timeout=3)
        except subprocess.TimeoutExpired: p.kill()
    except OSError:
        pass


def direct(profile, login, sec, timeout):
    """Plain `aws sso login`. It finishes with no person when consent was given once and a browser here is still
    signed in. When either is missing the CLI does not fail: it waits on its local callback. So the wait is bounded.
    -> 0 usable, 6 a person may be needed (the text says which of three causes it was)."""
    v = cli_version()
    if v is None or v < MIN_CLI:
        say("AWS CLI %s is too old for an unattended login: before 2.22.0 `aws sso login` uses a device code, which"
            % (".".join(str(x) for x in v) if v else "(version not read)"))
        say("needs a person every time. Nothing was started.")
        return 6
    rescue_after, poll = knob("SSO_RESCUE_AFTER", 15), knob("SSO_POLL", 3)
    base = tokens()
    fd, out_path = tempfile.mkstemp(prefix="aws-sso-login.", suffix=".out")
    try:
        p = subprocess.Popen(["aws", "sso", "login", "--profile", login], stdout=fd, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
    except OSError as e:
        os.close(fd); say("could not start `aws sso login` (%s)" % type(e).__name__); return 6
    os.close(fd)
    t0, wall0, rescued, opened_at = time.monotonic(), time.time(), False, 0

    def cli_said():
        try:
            with open(out_path, errors="replace") as f: return f.read(20000)
        except OSError: return ""

    def done(msg):
        ok, said = probe(profile)
        if not ok: return False
        stop(p)
        try: os.unlink(out_path)
        except OSError: pass
        say(msg); report(profile, login, sec, ok, said)
        return True

    while True:
        w = int(time.monotonic() - t0)
        # Success is a new token in the cache and a profile that works, not the CLI exiting: it can linger after
        # it has logged in.
        if advanced(base, tokens()) and done("DIRECT LOGIN OK: unattended, %ds, no person needed (new token in the cache)." % w):
            return 0
        if p.poll() is not None:
            if done("DIRECT LOGIN OK: `aws sso login` finished in %ds." % w): return 0
            say("`aws sso login` exited (code %s) after %ds and the profile still cannot get credentials. It said:" % (p.returncode, w))
            for l in [x for x in AUTHORIZE.sub("<authorize URL>", cli_said()).splitlines() if x.strip()][-4:]: say("  " + l[:200])
            return 6
        if w >= timeout: break
        # The rescue. The CLI says it is opening the browser and can fail to bring up a tab; it then waits on its
        # callback exactly as it does when the sign-in has expired. Opening its URL once ourselves settles which it
        # is. Only while the CLI is still waiting: after a login that worked, a second open would land on a closed
        # listener and show the person an error page for a login that succeeded.
        if not rescued and w >= rescue_after:
            m = AUTHORIZE.search(cli_said())
            if m:
                rescued, opened_at, op = True, w, opener()
                if op:
                    say("no answer after %ds: opening the CLI's authorize URL once" % w)
                    try: subprocess.run([op, m.group(0)], capture_output=True, timeout=20)
                    except (OSError, subprocess.SubprocessError): say("  it could not be opened")
                else:
                    say("no answer after %ds, and there is nothing here to open a URL with (no desktop?)" % w)
        time.sleep(poll)

    stop(p)
    slept = (time.time() - wall0) - (time.monotonic() - t0) > 30
    had_url = bool(AUTHORIZE.search(cli_said()))
    say("direct login: still no answer after %ds. Stopped it." % timeout)
    if slept:
        say("The machine slept during the attempt, so this is not a result. Run it once more before telling anyone.")
    elif rescued:
        say("A tab was opened (at %ds) and still nothing came back. That is a real sign-in requirement: the browser's" % opened_at)
        say("Identity Center sign-in has ended (sign-in and MFA are needed), or consent for this client is missing.")
        say("A person is needed.")
    elif had_url:
        say("The CLI gave an authorize URL, but no tab was opened by this script (SSO_RESCUE_AFTER=%d against a wait" % rescue_after)
        say("of %ds). That alone can explain it. This is NOT evidence that a person is needed: run it again with a" % timeout)
        say("longer --timeout.")
    else:
        say("The CLI gave no authorize URL at all, so it failed before reaching a browser. Check the network and the")
        say("profile's configuration. Its output: %s" % out_path)
    return 6


# ---------------------------------------------------------------------------------------------- main
def main():
    args, mode, profile, timeout = sys.argv[1:], "auto", "", knob("SSO_DIRECT_TIMEOUT", 90)
    i = 0
    while i < len(args):
        a = args[i]
        if a in ("-h", "--help"): print(__doc__.strip()); return 0
        if a in ("--check", "--direct", "--human", "--explain"): mode = a[2:]
        elif a == "--timeout":
            i += 1
            if i >= len(args) or not args[i].isdigit() or int(args[i]) < 1: die("--timeout needs a number of seconds")
            timeout = int(args[i])
        elif a.startswith("-"): die("unknown option '%s' (a profile is given by its bare name: sso-login.py my-profile)" % a)
        elif profile: die("one profile at a time ('%s' and '%s' were given)" % (profile, a))
        else: profile = a
        i += 1
    src = "the command line"
    if not profile: profile, src = default_profile()
    if not profile:
        die("no profile. Name one (sso-login.py <profile>), or set \"aws_sso_profile\" in ~/.claude/fleet-kit/config.json, "
            "or export AWS_SSO_LOGIN_PROFILE")
    if not PROFILE_OK.match(profile): die("'%s' is not a profile name this script takes" % profile[:60])
    cp, path = aws_config()
    if cp is None: die("the AWS config (%s) could not be read. Set a profile up first: aws configure sso" % path.replace(HOME, "~"))
    login, sec = resolve(cp, profile)
    if login is None: die(sec)

    if mode == "explain":
        v, op = cli_version(), opener()
        say("profile     %s (from %s)%s" % (profile, src, "" if login == profile else "; it signs in through %s" % login))
        say("aws cli     %s" % ("not found on PATH" if not shutil.which("aws") else "version not read" if v is None else
                                 ".".join(str(x) for x in v) + ("" if v >= MIN_CLI else ": too old, 2.22.0 or later is needed for an unattended login")))
        say("browser     %s" % ("`%s` is available" % op if op else "nothing to open a URL with: an unattended login cannot work here"))
        return 0 if shutil.which("aws") and v is not None and v >= MIN_CLI and op else 1
    if mode == "human": human(login); return 0
    if not shutil.which("aws"): die("the aws CLI is not on PATH")

    if mode == "direct":
        rc = direct(profile, login, sec, timeout)
        if rc: say(""); human(login)
        return rc
    ok, said = probe(profile)
    report(profile, login, sec, ok, said)
    if mode == "check": return 0 if ok else 2
    if ok: return 0
    if offline(said):
        say(""); say("That reads as a network problem, not an expired login. Nothing was started.")
        return 1
    say(""); say("--- not usable: trying the direct login (unattended while a browser here is signed in) ---")
    if direct(profile, login, sec, timeout) == 0: return 0
    wait = knob("SSO_RECHECK_AFTER", 60)
    say(""); say("--- checking once more in %ds before asking anyone ---" % wait)
    time.sleep(wait)
    ok, said = probe(profile)
    report(profile, login, sec, ok, said)
    if ok: return 0
    say(""); human(login)
    return 6


if __name__ == "__main__":
    sys.exit(main())
