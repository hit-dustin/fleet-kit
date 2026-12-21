#!/usr/bin/env python3
"""conf.py <key> [default] -- print one string value from ~/.claude/fleet-kit/config.json, or the default."""
import json, os, sys

F = os.path.expanduser("~/.claude/fleet-kit")
key = sys.argv[1] if len(sys.argv) > 1 else ""
default = sys.argv[2] if len(sys.argv) > 2 else ""
try:
    with open(os.path.join(F, "config.json")) as f: d = json.load(f)
    v = d.get(key) if isinstance(d, dict) else None
except (OSError, ValueError):
    v = None
print(v.strip() if isinstance(v, str) and v.strip() and "\n" not in v else default)
