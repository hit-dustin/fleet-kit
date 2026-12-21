#!/usr/bin/env bash
# update-sums.sh — rewrite the SUMS block at the top of tests/test-runner.sh.
# That test refuses to run unless the kit files it executes are the ones recorded there. Run this after changing
# any of them, then queue or run the test again.
set -eu
KIT="$(cd "$(dirname "$0")/.." && pwd)"; cd "$KIT"
sums="$(shasum -a 256 install.sh bin/fleet lib/runner.py lib/waiting.py lib/roster.sh lib/conf.py \
  templates/roster.tsv templates/config.json templates/CLAUDE.md templates/settings-runner.json)"
python3 -I - "$sums" <<'EOF'
import re, sys
p = "tests/test-runner.sh"; s = open(p).read()
new = "# SUMS-BEGIN\nSUMS='\n" + sys.argv[1] + "\n'\n# SUMS-END"
s2, n = re.subn(r"# SUMS-BEGIN\n.*?# SUMS-END", lambda m: new, s, flags=re.S)
if n != 1: sys.exit("update-sums.sh: no SUMS block in " + p)
open(p, "w").write(s2)
EOF
echo "tests/test-runner.sh: SUMS block rewritten ($(printf '%s\n' "$sums" | wc -l | tr -d ' ') files)"
