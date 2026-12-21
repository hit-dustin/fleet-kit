#!/usr/bin/env bash
# roster.sh — read roster.tsv, the one list of who is in the fleet. Every kit script asks this.
#   roster.sh keys                  keys in file order (the order `fleet up` starts them)
#   roster.sh get <key> <field>     title | home | dirs | model | effort   (~ expanded; dirs one per line)
#   roster.sh has <key>             exit 0 if the key is in the roster
#   roster.sh titles                key \t title, one member per line
#   roster.sh key-of <title>        the key whose title this is (case-insensitive); exit 1 if none
#   roster.sh bad                   the numbers of lines that are neither a comment nor a member (not read)
# A member line is TAB-separated: key, title, home, dirs, model, effort. A line with no tab in it is split on
# runs of two or more spaces instead, so a roster typed with spaces still reads. `-` or nothing = the default.
set -u
F="$HOME/.claude/fleet-kit"; R="$F/roster.tsv"
[ -f "$R" ] || { echo "roster.sh: no roster at $R" >&2; exit 4; }
# One awk pass: number the lines, drop comments and blanks, normalise the separators, then keep (or, for `bad`,
# report) by whether the key and the title are there. A key is 2 to 31 characters: a lower-case letter, then
# lower-case letters, digits and dashes.
scan(){ # $1 = good | bad
  awk -v want="$1" '
    { sub(/\r$/, "") }
    /^[ \t]*(#|$)/ { next }
    { l = $0
      if (index(l, "\t") == 0) gsub(/  +/, "\t", l)
      n = split(l, c, "\t"); out = ""
      for (i = 1; i <= n; i++) { gsub(/^ +| +$/, "", c[i]); out = out (i > 1 ? "\t" : "") c[i] }
      ok = (n >= 2 && c[1] ~ /^[a-z][a-z0-9-]+$/ && length(c[1]) <= 31 && c[2] != "" && !(c[1] in seen))
      if (ok) seen[c[1]] = 1
      if (want == "good" && ok) print out
      if (want == "bad" && !ok) print NR
    }' "$R"
}
rows(){ scan good; }
val(){ v="$(printf '%s\n' "$1" | cut -f"$2")"; [ "$v" = - ] && v=""; printf '%s' "$v"; }
case "${1:-}" in
  keys) rows | cut -f1 | tr '\n' ' ' | sed 's/ $//'; echo ;;
  get)
    k="$(printf '%s' "${2:?key}" | tr 'A-Z' 'a-z')"; f="${3:?field}"
    line="$(rows | awk -F'\t' -v k="$k" '$1==k' | head -1)"; [ -n "$line" ] || exit 1
    case "$f" in
      title) val "$line" 2; echo ;;
      home) h="$(val "$line" 3)"
            [ -n "$h" ] || h="$(python3 -I "$F/lib/conf.py" homes '~/fleet')/$k"
            printf '%s\n' "$h" | sed "s|^~|$HOME|" ;;
      dirs) d="$(val "$line" 4)"; [ -n "$d" ] || exit 0
            printf '%s\n' "$d" | tr ',' '\n' | sed -e 's/^ *//' -e 's/ *$//' -e "s|^~|$HOME|" ;;
      model) val "$line" 5; echo ;;
      effort) val "$line" 6; echo ;;
      *) echo "roster.sh: unknown field $f" >&2; exit 4 ;;
    esac ;;
  titles) rows | cut -f1,2 ;;
  key-of) rows | awk -F'\t' -v t="$(printf '%s' "${2:?title}" | tr 'A-Z' 'a-z')" 'tolower($2)==t{print $1; f=1; exit} END{exit !f}' ;;
  has) rows | awk -F'\t' -v k="$(printf '%s' "${2:?key}" | tr 'A-Z' 'a-z')" '$1==k{f=1} END{exit !f}' ;;
  bad) scan bad | tr '\n' ' ' | sed 's/ $//'; echo ;;
  *) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
