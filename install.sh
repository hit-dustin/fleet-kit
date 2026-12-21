#!/usr/bin/env bash
# install.sh — install or update the fleet starter kit under ~/.claude/fleet-kit.
#
#   ./install.sh                        the queue and idle compaction (compaction starts in shadow: it only measures)
#   ./install.sh --with runner          ...and the runner: /fleet-run executes queued commands (it starts in shadow too)
#   ./install.sh --with aws-login       ...and a skill that lets a session renew an AWS SSO login (see the README first)
#   ./install.sh --without compaction   leave a feature out
#   ./install.sh --features queue       exactly these, comma-separated: queue, runner, compaction, aws-login (or `none`)
#   ./install.sh --owner "Ada"          your name as your sessions will read it (first install only)
#   ./install.sh --no-link              do not link ~/.local/bin/fleet
#   ./install.sh --print-settings       print the runner's deny rules for your Claude Code settings, and exit
#
# Run it again to update the code. Your roster, config, queue, logs and rules files are never overwritten, and
# the features you chose stay as they are unless you pass --with, --without or --features.
#
# What it touches: ~/.claude/fleet-kit, one symlink ~/.local/bin/fleet (only if nothing is there), and on the
# first install a starter rules file in your homes folder (only if none is there). It never edits Claude Code's
# settings: the lines the runner wants there are printed for you to add by hand.
set -eu
die(){ printf 'install.sh: %s\n' "$*" >&2; exit 1; }
[ -n "${HOME:-}" ] && [ -d "$HOME" ] || die "\$HOME is not a folder"
SRC="$(cd "$(dirname "$0")" && pwd)"
T="$HOME/.claude/fleet-kit"
[ -f "$SRC/bin/fleet" ] && [ -f "$SRC/mod/.claude-plugin/plugin.json" ] || die "run this from the kit's own folder (bin/ and mod/ are not beside it)"
[ "$SRC" != "$T" ] || die "this is the installed copy. Run install.sh from the kit you downloaded"

deny_rules(){ sed "s|__HOME__|$HOME|g" "$SRC/templates/settings-runner.json"; }

with=""; without=""; exact=""; exact_set=0; owner=""; link=1
while [ $# -gt 0 ]; do
  case "$1" in
    --with)     with="$with ${2:?--with needs a feature}"; shift 2 ;;
    --without)  without="$without ${2:?--without needs a feature}"; shift 2 ;;
    --features) exact="$(printf '%s' "${2:?--features needs a list}" | tr ',' ' ')"; exact_set=1; shift 2 ;;
    --owner)    owner="${2:?--owner needs a name}"; shift 2 ;;
    --no-link)  link=0; shift ;;
    --print-settings) deny_rules; exit 0 ;;
    -h|--help)  sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option $1 (see --help)" ;;
  esac
done
[ "$exact" = none ] && exact=""
for f in $with $without $exact; do
  case "$f" in queue|runner|compaction|aws-login) ;; *) die "no feature called '$f': queue, runner, compaction, aws-login" ;; esac
done
if [ -n "$owner" ]; then
  printf '%s' "$owner" | python3 -I -c 'import re,sys; sys.exit(0 if re.fullmatch(r"[^\n\r\t`]{1,60}", sys.stdin.read()) else 1)' \
    || die "--owner takes one line of up to 60 characters, with no tab and no backtick"
fi

# A folder this kit did not make is left alone.
if [ -e "$T" ] && [ ! -f "$T/KIT" ]; then
  [ -d "$T" ] && [ -z "$(ls -A "$T" 2>/dev/null)" ] || die "$T exists and is not a fleet-kit install (no KIT file in it). Not touching it"
fi

# --- which features -----------------------------------------------------------------------------
if [ "$exact_set" = 1 ]; then feats="$exact"
elif [ -f "$T/features" ]; then feats="$(grep -x -e queue -e runner -e compaction -e aws-login "$T/features" | tr '\n' ' ' || true)"
else feats="queue compaction"; fi
for f in $with; do case " $feats " in *" $f "*) ;; *) feats="$feats $f" ;; esac; done
for f in $without; do feats="$(printf '%s\n' $feats | grep -vx "$f" | tr '\n' ' ' || true)"; done
has(){ case " $feats " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }
if has runner && ! has queue; then die "the runner runs queue items, so it needs the queue feature too"; fi
changed_features=0; [ "$exact_set" = 1 ] || [ -n "$with$without" ] && changed_features=1

ver="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$SRC/mod/.claude-plugin/plugin.json")" || die "python3 could not read the kit's version"
first=1; [ -f "$T/KIT" ] && first=0

# --- the code ------------------------------------------------------------------------------------
mkdir -p "$T/bin" "$T/lib" "$T/mod" "$T/templates" "$T/state" "$T/log"
cp "$SRC/bin/fleet" "$T/bin/fleet"
for f in conf.py roster.sh session-ready.py waiting.py; do cp "$SRC/lib/$f" "$T/lib/$f"; done
chmod 755 "$T/bin/fleet" "$T/lib/conf.py" "$T/lib/roster.sh" "$T/lib/session-ready.py" "$T/lib/waiting.py"
# The runner's code is on disk only when you chose it.
if has runner; then cp "$SRC/lib/runner.py" "$T/lib/runner.py"; chmod 755 "$T/lib/runner.py"
else rm -f "$T/lib/runner.py"; fi
cp -R "$SRC/mod/." "$T/mod/"
# The AWS login skill too: its source under skills/, and the copy the mod loads (`fleet feature off aws-login`
# removes only that copy).
rm -rf "${T:?}/skills/aws-sso-login" "${T:?}/mod/skills/aws-sso-login"
if has aws-login; then
  mkdir -p "$T/skills" "$T/mod/skills"
  cp -R "$SRC/skills/aws-sso-login" "$T/skills/aws-sso-login"
  cp -R "$SRC/skills/aws-sso-login" "$T/mod/skills/aws-sso-login"
fi
cp "$SRC/templates/roster.tsv" "$SRC/templates/config.json" "$SRC/templates/CLAUDE.md" "$SRC/templates/settings-runner.json" "$T/templates/"
[ -f "$SRC/README.md" ] && cp "$SRC/README.md" "$T/README.md"
printf '%s\n' "$ver" > "$T/KIT"

# --- your files: made once, never overwritten ---------------------------------------------------------
[ -f "$T/roster.tsv" ] || cp "$SRC/templates/roster.tsv" "$T/roster.tsv"
[ -f "$T/sessions.tsv" ] || : > "$T/sessions.tsv"
if [ ! -f "$T/config.json" ]; then
  python3 -I - "$SRC/templates/config.json" "$T/config.json" "$owner" <<'PY'
import json, sys
src, dst, owner = sys.argv[1:4]
d = json.load(open(src)); d["owner"] = owner
with open(dst, "w") as f: json.dump(d, f, indent=2); f.write("\n")
PY
elif [ -n "$owner" ]; then
  echo "note: config.json is already there, so --owner was not written. Set \"owner\" in $T/config.json."
fi
if [ ! -f "$T/features" ] || [ "$changed_features" = 1 ]; then
  : > "$T/features.new"; for f in queue runner compaction aws-login; do if has "$f"; then echo "$f" >> "$T/features.new"; fi; done
  mv "$T/features.new" "$T/features"
fi

# --- the command ---------------------------------------------------------------------------------
B="$HOME/.local/bin/fleet"; linked="no"
if [ "$link" = 1 ]; then
  if [ -L "$B" ] && [ "$(readlink "$B")" = "$T/bin/fleet" ]; then linked="yes"
  elif [ -e "$B" ] || [ -L "$B" ]; then linked="other"
  else mkdir -p "$HOME/.local/bin"; ln -s "$T/bin/fleet" "$B"; linked="yes"; fi
fi

# --- starter rules, in the folder above every member's home ----------------------------------------
homes="$(python3 -I "$T/lib/conf.py" homes '~/fleet' | sed "s|^~|$HOME|")"
rules="skipped"
if [ "$first" = 1 ]; then
  mkdir -p "$homes"
  if [ -f "$homes/CLAUDE.md" ]; then rules="kept"
  else
    python3 -I - "$SRC/templates/CLAUDE.md" "$homes/CLAUDE.md" "$(python3 -I "$T/lib/conf.py" owner 'the owner')" <<'PY'
import sys
src, dst, owner = sys.argv[1:4]
t = open(src).read().replace("{{Owner}}", owner[:1].upper() + owner[1:]).replace("{{OWNER}}", owner)
with open(dst, "w") as f: f.write(t)
PY
    rules="written"
  fi
fi

# --- what happened, and what is next ----------------------------------------------------------------
echo "fleet-kit $ver $([ "$first" = 1 ] && echo installed || echo updated) at $T"
echo "features: $(printf '%s ' $feats | sed 's/ $//')$([ -z "$(printf '%s' $feats)" ] && echo '(none)')"
case "$linked" in
  yes)   echo "command:  fleet  ($B)"
         case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) echo "          $HOME/.local/bin is not on your PATH: add it, or call $T/bin/fleet" ;; esac ;;
  other) echo "command:  something else is already at $B, so it was not replaced. Call $T/bin/fleet, or alias it." ;;
  no)    echo "command:  $T/bin/fleet  (not linked)" ;;
esac
case "$rules" in
  written) echo "rules:    $homes/CLAUDE.md  (starter rules every member reads; edit them)" ;;
  kept)    echo "rules:    $homes/CLAUDE.md was already there and was left as it is. The kit's starter rules: $T/templates/CLAUDE.md" ;;
esac
if ! python3 -I -c 'import sys, zoneinfo; sys.exit(0 if sys.version_info >= (3, 9) else 1)' 2>/dev/null; then
  echo "WARNING:  python3 3.9 or later is needed, and was not found."
fi
if ! command -v claude >/dev/null 2>&1; then echo "WARNING:  claude is not on your PATH. Install Claude Code first."; fi
cat <<EOF

Next:
  1. Put your members in $T/roster.tsv (one line each; the file explains the fields).
  2. fleet doctor                 checks the install
  3. fleet up                     starts every member in the background;  fleet <key> --here  attaches to one
  4. fleet list                   who is up
     fleet waiting                what your sessions have queued for you
     fleet feature                what is switched on
EOF
if has compaction; then
  echo "     fleet compaction live       idle compaction is in shadow (it measures and compacts nothing) until you say this"
fi
if has aws-login; then
  cat <<EOF

THE AWS LOGIN SKILL is installed: a session can renew an AWS SSO login by itself while your browser stays signed in.
Before it can work: AWS CLI 2.22.0 or later; a profile made with \`aws configure sso\`; and one login by hand
(aws sso login --profile <profile>: sign in, then click Allow). Put the profile's name in "aws_sso_profile" in
$T/config.json, then run \`fleet doctor\`. What it cannot do is in the README, under "AWS login".
EOF
fi
if has runner; then
  cat <<EOF

THE RUNNER is installed and in shadow: /fleet-run decides and logs, and runs nothing, until  fleet runner live.
Before that, add these deny rules to "permissions" in ~/.claude/settings.json, by hand. They keep a session's
own Bash tool from calling the runner, which is meant for your typing only. \`fleet doctor\` tells you which are missing.

EOF
  deny_rules
fi
exit 0
