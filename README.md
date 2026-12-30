# Fleet starter kit

A fleet is a handful of named Claude Code sessions that run in the background on your machine, each with a role
and a folder of its own, all working for you. This kit gives you the parts that make that manageable:

- **A launcher**, `fleet`: one roster file says who is in the fleet; `fleet up` starts them, `fleet list` shows
  who is up, `fleet <key> --restart` cycles one without losing its conversation.
- **A waiting queue**: when a session needs something only you can give (a permission, a risky command, a
  decision), it puts one line in a list instead of burying the question in a transcript. You read the list in one
  place.
- **Four commands in every session**: `/fleet-run`, `/fleet-show`, `/fleet-check`, `/fleet-revert`, which read
  that queue and, if you switch the runner on, run its items by id.
- **Idle compaction**: a long session that sits idle is summarised just before its prompt cache expires, so the
  next wake does not pay to re-read everything.
- **Starter rules**: a short `CLAUDE.md` every member reads, about how members treat each other and you.
- **An AWS login skill** (optional): lets a session renew an AWS SSO login without you while your browser stays
  signed in.

Each part is a feature you can leave out. Nothing here is tied to a particular project.

## Requirements

- macOS. The scripts are written for the bash and tools macOS ships. Linux has not been tried.
- Claude Code 2.1.287 or later, with background sessions (`claude agents` must answer). Written against 2.1.353.
- `python3` 3.9 or later.
- iTerm2, only for `fleet <key> --tab`.

## Install

    ./install.sh                         # the queue and idle compaction
    ./install.sh --with runner           # ...and the runner (see "The runner" before you choose it)
    ./install.sh --with aws-login        # ...and the AWS login skill (see "AWS login")
    ./install.sh --without compaction    # leave a feature out
    ./install.sh --owner "Your Name"     # how your sessions will refer to you

It writes `~/.claude/fleet-kit`, links `~/.local/bin/fleet` if nothing is there, and on the first install puts
the starter rules at `~/fleet/CLAUDE.md` if no file is there. It never edits Claude Code's settings. Run it
again to update the code: your roster, config, queue, logs, rules and feature choices are left as they are.

To remove the kit: `fleet down`, delete `~/.local/bin/fleet` and `~/.claude/fleet-kit`. Your sessions'
conversations and home folders are not the kit's and stay.

## Your first fleet

1. Open `~/.claude/fleet-kit/roster.tsv` and add a line for each member. The file explains the six fields; only
   the key and the title are needed:

       lead    Lead    -    -                   -    -
       api     API     -    ~/code/api          -    -

2. `fleet doctor` checks the install and the roster.
3. Start each member once by hand: `fleet lead --here` starts it and attaches your terminal. The first time
   Claude Code sees a folder it asks whether you trust it, and a background start can sit on that prompt
   unseen. The same goes for each folder in a member's `dirs`: open it in Claude Code once and accept.
   `fleet doctor` lists the folders with no trust recorded.
   After that, `fleet up` starts every member in the background, and `fleet api --tab` opens one in a new
   iTerm2 tab. Background sessions also appear in the Claude app.
4. Give each member its role in the `CLAUDE.md` of its home folder (`~/fleet/<key>/CLAUDE.md`; the launcher
   writes a first one). The rules all members share are one folder up, in `~/fleet/CLAUDE.md`.

| Command | What it does |
|---|---|
| `fleet list` | every member: up, asleep, stopped or not started, with its session id |
| `fleet up [key...]` / `fleet down [key...]` | start what is not up; stop through the daemon (conversations are kept) |
| `fleet <key>` | resume that member, or start it the first time |
| `fleet <key> --here` / `--tab` | ...and attach to it |
| `fleet <key> --print` | show the command that would run, and exit |
| `fleet <key> --restart [--wait <min>]` | restart a live member in place, only when it is idle |
| `fleet <key> --relaunch` | stop it and resume it with the flags the roster gives it today |
| `fleet <key> --fresh` | a new conversation for the member |
| `fleet wake <key>...` | bring back a member whose process has exited; never starts a new conversation |
| `fleet waiting` | the queue |
| `fleet feature` | what is switched on |
| `fleet doctor` | check the install |

Things that are worth knowing before they surprise you:

- **A session is found by its title.** Do not rename a member's session by hand, and do not give two members one
  title. If two sessions answer to one title the launcher stops and tells you which to stop.
- **Memory follows the home folder.** A member always starts from its roster home, so its memory and its own
  `CLAUDE.md` stay with it. Changing a member's home is starting a new member.
- **Restart and relaunch differ.** `--restart` keeps the session id, the conversation and the flags the session
  was first launched with. A roster change (a new folder, another model) reaches a live member only through
  `--relaunch`, which stops it and resumes the conversation under a new job.
- **Give a member a turn after a relaunch.** Claude Code writes the new job's conversation file at its first turn.
  Until then a respawn brings it back empty, so `--restart` refuses. If the member goes to sleep before that turn,
  bring it back with `fleet wake <key>`, which goes by the conversation on record, not from the agents view.
- **A sleeping member is not a stopped one.** After hours idle the daemon lets a session's process exit and still
  lists it. A message does not wake it; `fleet wake <key>` does.
- **A session cannot restart itself**, and the launcher will not restart one that is mid-turn, has work in
  flight, or has a tool call waiting on you.
- `permission_mode` in `config.json` is passed to every launch (`default`, `acceptEdits`, `auto`, `plan`,
  `dontAsk`). The launcher never passes `bypassPermissions`.

## The queue

A session queues what waits on you and gives you the id:

    fleet waiting add --from api --what "Drop the unused staging tables (list in the script)" \
        --cmd "bash ~/fleet/api/scripts/drop-staging.sh"
    queued w12: Drop the unused staging tables (list in the script)
      pinned ~/fleet/api/scripts/drop-staging.sh sha256 3f1c...

You see it with `fleet waiting` in a terminal, or `/fleet-run` (the list) and `/fleet-show w12` (one item in
full, with its exact command) in any session. When it is settled, the session, or you, closes it:
`fleet waiting done w12 --note "ran, 14 tables dropped"`.

A script named by `--cmd` is pinned by its sha256 when it is queued, and so are the code files beside it that it
names. The pin matters once the runner is on: an item whose script changed after queueing is refused.

The starter rules tell your sessions to use the queue this way. Without that habit the queue stays empty: it is
a convention your sessions follow, not something the kit can force.

## The four commands

Typed the same at the terminal and in the Claude app:

| Command | What it does |
|---|---|
| `/fleet-run` | lists what is waiting on you that has a command |
| `/fleet-show w12` | one item in full; it never runs anything |
| `/fleet-run w12 w15` | with the runner off: prints each command for you to run by hand. With it on: runs them |
| `/fleet-check w12` / `/fleet-revert w12` | for an item whose command is `bash <path>/apply.sh`: the same line with `--check` or `--revert` |

They answer only your own typing. Claude Code stamps where each command came from, and the mod answers two
stamps: an Enter at the terminal and a message from the Claude app. A schedule, another session, `claude -p` or
an unstamped line is refused before anything is read. A session cannot invoke them through its tools.

One thing looks odd the first time: if the first thing you type in a session, within two minutes of its start
or of the mod reloading, is one of these commands, it is not run. You are asked to send it again. That is deliberate. The prompt a new
session is started with arrives with the same stamp as your typing, so one shell line could otherwise start a
session whose first words are `/fleet-run`.

A `!` line sent from the Claude app is a plain message there and runs nothing. The mod tells the session so, and
which `/fleet-...` line you would type instead.

## The runner (optional)

With the runner off, the four commands only read the queue. With it on, `/fleet-run w12` executes the queued
command on your machine, from a message. Decide whether you want that. It is not installed unless you ask
(`./install.sh --with runner`), and it starts in shadow: it decides and logs, and runs nothing, until
`fleet runner live`.

What it runs: an open queue item, named by its id, and nothing else. It never takes a command from a message.

What it refuses, each with one line: an id that is not in the queue; a closed item; an item with no command; a
script that changed since it was queued, or that was never pinned; anything on the line that is not an id. If
one id of several cannot run, none does. Items run in order and stop at the first that fails.

Its limits from a session: 20 runs an hour, 540 seconds a message, output capped and URLs cut to scheme and
host. Every decision is a row in `~/.claude/fleet-kit/log/runner.log`.

In a plain terminal, `fleet run w12` runs an item the same way, with no hourly cap and no time limit.

**What keeps a session from using it on its own.** A command the runner starts is not seen by Claude Code's
permission checks. So a session that could call the runner could queue a command and run it unchecked. Four
things stand in the way, and you should know how far each goes:

1. The `/fleet-...` commands answer only the stamps Claude Code gives your typing. This is the strong one.
2. `fleet run` refuses inside any shell Claude Code started (it reads the `CLAUDECODE` variable). That stops
   an ordinary call from a session's Bash tool. It does not stop a process that clears the variable.
3. Deny rules in your Claude Code settings, which the installer prints and `fleet doctor` checks. Add them by
   hand to `permissions.deny` in `~/.claude/settings.json`. They match the command a session would type; they do
   not match every way of reaching a file.
4. The starter rules tell your sessions that these commands and switches are yours.

None of the last three is proof against a session that sets out to get around it. They are there so that an
honest mistake is refused and visible. If your sessions run with permission checks off, do not switch the
runner on.

Switches: `fleet feature on|off runner`, `fleet runner shadow|live|off`. Before the first `fleet runner live`,
run its tests yourself: `bash tests/test-runner.sh` (about half a minute, in a throwaway home folder).

## Idle compaction

Fifty minutes after a turn ends with no new prompt, while the one-hour prompt cache is still warm, the mod asks
Claude Code to compact the session once. The next wake then starts from a summary instead of paying to write the
whole context to the cache again. It stands down when the saving would be small, when the machine slept through
the moment, and after six compactions in a day.

It starts in shadow: it writes numbers to `~/.claude/fleet-kit/state/compaction/ledger/` and compacts nothing.
Read a few days of them, then `fleet compaction live` (every session) or `fleet compaction live api web` (those
members only). `fleet compaction off` stops it. To hold one member back for a while, create the file
`~/.claude/fleet-kit/state/compaction/hold/<key>`.

A compaction replaces the conversation with a summary. The starter rules tell sessions to write down what must
outlast a conversation when it happens. Whether this saves you money depends on how long your sessions idle and
how large their contexts get: measure in shadow first.

## AWS login (optional)

`./install.sh --with aws-login` gives every member a skill, `aws-sso-login`. When an AWS call fails because the
IAM Identity Center (SSO) sign-in has lapsed, a session can renew it by itself instead of stopping to ask you.

It runs one script. The script first checks whether the profile can get credentials. Only if it cannot, it runs
plain `aws sso login` with a bounded wait, and reports either that the profile works again or that a person is
needed, and why. It never uses a device code and it prints no token.

**Before it can work** (`fleet doctor` checks the first three):

- AWS CLI 2.22.0 or later. Older versions sign in with a device code, which needs you every time.
- A profile made with `aws configure sso`. Put its name in `aws_sso_profile` in `config.json`. A role profile
  that has such a profile as its `source_profile` works too.
- A desktop session on the same machine: the login goes through your default browser and back to a local port.
- One login by hand: `aws sso login --profile <profile>`, sign in, pass MFA, click Allow. The unattended
  path reuses that sign-in and that consent.

**What it cannot do:**

- It renews a sign-in you made. It does not sign in for you, pass MFA, or get past a policy that asks for a
  fresh sign-in. When your browser's sign-in to the AWS access portal ends, the next login gets no answer and
  the script says a person is needed.
- How long that browser sign-in lasts is your organization's setting. AWS's default is 8 hours; an
  administrator can set 15 minutes to 90 days, and an external identity provider can end it sooner. With the
  default you sign in by hand about once a working day.
- It works only for IAM Identity Center profiles: not static keys, `credential_process` or other SAML tools.
- No SSH-only hosts, containers or CI: the browser and the script must be on one machine.
- It opens or reuses a browser tab for a moment at each login. If your default browser is not the one signed in
  to the access portal, it gets no answer.
- It cannot tell an ended sign-in from missing consent: both are a tab that opened and nothing coming back.
- If the machine sleeps during an attempt the result means nothing; the script says so and is run once more.
- A session asks your permission to run the script unless your Claude Code settings allow it. That is your
  choice; the kit does not change it.
- Tested against a stand-in `aws` (`bash tests/test-aws-login.sh`). The path it follows was measured on one Mac
  against one organization. Linux is untried.

**Think before you install it.** With it, a session can keep your AWS access alive with nobody at the keyboard
for as long as your browser stays signed in. If you want every renewal to pass through your hands, leave it out.

To try it yourself: `python3 ~/.claude/fleet-kit/skills/aws-sso-login/scripts/sso-login.py --check`, and
`--explain` to see which profile it would use. To have the skill in sessions the launcher did not start, copy
`~/.claude/fleet-kit/skills/aws-sso-login` into `~/.claude/skills/`.

## Files

    ~/.claude/fleet-kit/
      roster.tsv          who is in the fleet                         yours
      config.json         owner, tz, homes, permission_mode, page_url, aws_sso_profile   yours
      features            one feature a line                          fleet feature on|off
      sessions.tsv        each member's transcript and launch folder  the launcher's
      state/              the queue, the mode switches, compaction's ledger
      log/                mod.log, runner.log
      bin/ lib/ mod/      the code; install.sh replaces these
      skills/             the AWS login skill, when you chose it

`config.json`: `owner` is the name your sessions read in the mod's messages; `tz` an IANA zone for times shown
to you (the queue stores UTC); `homes` the folder that holds the members' homes; `page_url` an `https` link the
command `/w` prints, if you keep a page of your own.

`fleet mod off` turns the whole mod off in every session at its next event; `fleet mod on` brings it back.

## What is left out

This is the portable core of a larger private setup. Not included, because each is tied to one team's
repositories and tools: merge gates and merge scripts, production probes, cost reports, memory tooling, and
anything that reads a particular project. The rules file is a starting set, not the full one.

## For whoever changes the kit

    claude plugin validate mod        # the mod's manifest and hooks
    claude plugin test mod            # the mod's tests
    bash tests/test-kit.sh            # installer, roster, launcher, queue: throwaway home, a stand-in claude
    bash tests/test-aws-login.sh      # the AWS login script: a stand-in aws, no real login
    bash tests/test-runner.sh         # the runner; run it yourself, not from a session

After changing a file the runner test executes, `bash tools/update-sums.sh` rewrites the checksums at its top.
The mod registers no `tool.call` hook, and a test keeps it so: on some builds any such hook made worktree
subagents refuse every command.
