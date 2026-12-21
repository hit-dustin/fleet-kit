---
name: aws-sso-login
description: Check and renew an AWS IAM Identity Center (SSO) login for an AWS CLI profile, without a person when a browser on this machine is still signed in. Use when the user says "sso login", "aws sso login", "refresh my aws session", "sso expired", "renew the aws token", or when an aws, kubectl or SDK call fails with "Token has expired and refresh failed", "Error loading SSO Token", "The SSO session associated with this profile has expired or is otherwise invalid", or an sts call exits 255.
---

# AWS SSO login

Renews the sign-in behind an AWS CLI profile that uses IAM Identity Center. One script does it, in this skill's
folder:

```bash
python3 scripts/sso-login.py [<profile>] [--check | --direct | --human | --explain] [--timeout SECS]
```

Run it by its full path (this skill's base directory, then `scripts/sso-login.py`). With no profile it uses
`AWS_SSO_LOGIN_PROFILE`, then `aws_sso_profile` in `~/.claude/fleet-kit/config.json`, then `AWS_PROFILE`. Name the
profile the failing command used. If that is a role profile with a `source_profile`, the script finds the profile
underneath that signs in and logs that one in.

**Just run it with no mode.** It checks first, logs in only when the profile cannot get credentials, checks once
more after a minute if the login got no answer, and only then says a person is needed. Give the call a timeout of
five minutes: the default mode can take about three.

| Mode | What it does | Exit |
|---|---|---|
| (none) | check, then direct login if needed, then one more check | 0 usable, 6 a person is needed, 1 network or configuration |
| `--check` | can the profile get credentials now? Never logs in | 0 usable, 2 login required |
| `--direct` | plain `aws sso login` with a bounded wait | 0 usable, 6 a person may be needed |
| `--human` | prints the line a person runs; runs nothing | 0 |
| `--explain` | which profile it would use, and what this machine is missing; no network | 0 ready, 1 not |

## Why it can work with no person

`aws sso login` sends the browser to an authorize page and waits for the answer on a local port. Two things make
that page answer by itself:

1. **Consent was given once** for this machine's client registration (the "Allow" page).
2. **A browser on this machine is still signed in** to the organization's AWS access portal.

While both hold, the script can log in again with nobody there. When either is missing the CLI does not fail. It
waits. So the script bounds the wait (90 seconds) and reports which case it saw.

How long the browser stays signed in is the organization's setting, not something this script or the CLI controls.
AWS's default is 8 hours and an administrator can set it from 15 minutes to 90 days. An external identity provider
can end it sooner. A role without admin rights cannot read the setting: you learn it lapsed when a login stops
getting an answer.

## Before the first use

A person does these once. `--explain` reports the first three.

- AWS CLI 2.22.0 or later. Older versions log in with a device code, which needs a person every time.
- A profile made with `aws configure sso`.
- A desktop session: the script and the browser run on the same machine, and the session's shell can open a URL
  (`open` on macOS). No SSH-only hosts, containers or CI.
- One login by hand: `aws sso login --profile <profile>`, sign in, pass MFA, click Allow.

## Reading exit 6

Read the text. It names one of three causes, and only the first means a person is needed.

| It says | Meaning | What to do |
|---|---|---|
| "A tab was opened ... and still nothing came back" | the browser sign-in ended, or consent is missing | run `--check` a minute later; if still not usable, give the person the `--human` line |
| "The CLI gave an authorize URL, but no tab was opened by this script" | the wait was shorter than the point where the script opens the URL itself | run it again with a longer `--timeout`. Not a sign-in problem |
| "The CLI gave no authorize URL at all" | the CLI failed before reaching a browser | check the network and the profile; the text names the CLI's output file |

If it says the machine slept during the attempt, run it once more. That is not a result.

## Rules

- **Never tell a person to sign in until a tab was opened and nothing came back.** A login that is only slow, or a
  tab that never opened, looks the same from outside.
- **Never start a device-code login on your own** (`aws sso login --use-device-code`). It replaces the client
  registration the unattended path relies on, so the next login stops at a consent page until a person clicks
  again. On one machine it also produced a token with no refresh token. The script has no such mode. If the
  person has no browser on this machine, that choice is theirs: give them the command and say what it costs.
- **Do not open the authorize URL yourself.** The script opens it once, and only while the CLI is still waiting. A
  second open after a login that worked shows the person an error page for a login that succeeded.
- **Check before logging in.** `aws sso login` runs a full flow even when the session is fine. The default mode and
  `--check` avoid that.
- **Trust the check, not a clock.** The cached token's expiry is printed as a hint. The access token renews itself
  on use while a refresh token is there, and a profile can keep working from a cached role credential after the
  token has gone. The test is whether the profile can get credentials now.
- One login covers every profile that shares the same `sso-session`. Do not log in once per profile.
- The profile is given as `--profile name`. A name that starts with a dash is refused.
- The script prints no access token, refresh token or client secret. Do not read `~/.aws/sso/cache` or
  `~/.aws/cli/cache` yourself.

## Limits

- It renews a sign-in the person already made in their browser. It does not sign in for them, pass MFA, or get
  past a policy that asks for a fresh sign-in.
- It works only for IAM Identity Center profiles. Not for static keys, `credential_process`, or other SAML tools.
- A login opens or reuses a tab in the person's default browser for a moment. If their default browser is not the
  one signed in to the access portal, it gets no answer.
- It cannot tell an ended browser sign-in from missing consent. Both are "a tab was opened and nothing came back".
- Measured on one Mac against one organization. The numbers in the script's output (how long a token lasts,
  whether it has a refresh token) are read from the cache each time because they differ between organizations.
  Linux is untried.
