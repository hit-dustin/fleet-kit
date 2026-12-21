# fleet-kit mod

The Claude Code plugin half of the fleet starter kit. The launcher loads it into every member it starts
(`--plugin-dir ~/.claude/fleet-kit/mod`). It is not meant to be installed alone: it reads its switches, its
queue tool and its optional runner from `~/.claude/fleet-kit`.

- `hooks/register.ts`: the four commands over the waiting queue, and the note a session gets when a `!` line
  arrives from the Claude app.
- `hooks/compaction.ts`: idle-warm compaction.
- `hooks/paths.ts`: where the kit lives and which features are on.

Each part is behind a feature switch (`fleet feature`), and `fleet mod off` passes every hook straight through.
It registers no `tool.call` hook. Check it with `claude plugin validate .` and `claude plugin test .`.
