// Idle-warm compaction (feature `compaction`).
//
// A long session that sits idle past its prompt cache's lifetime pays to write its whole context again at the
// next wake. Fifty minutes after a turn ended with no prompt since, while the one-hour cache is still warm, this
// calls the engine's own compaction once, so the next wake starts from a short summary instead.
// It never clears, never submits a prompt, never calls a model itself and never changes what a hook beneath it returns.
//
// It registers no hook itself: a plugin has one hooks module, and an event is hooked once in it. register.ts
// owns the hooks and calls the observers below (seePrompt, seeTurn, seeEnd), each after or beside `next(e)`,
// never in its place. No observer throws.
//
// What it writes, one JSON line each, to <root>/state/compaction/ledger/<session id, 8 chars>.jsonl:
//   turn      at the end of a main-session turn: what woke it (the prompt's origin kind), the idle gap before it,
//             the context fill, the model, the turn's own token usage as the engine reports it
//   idle      fifty minutes after a turn ended with no prompt since: the moment the trigger acts or would act.
//             In shadow nothing is done. Live, `stood` names the guard that kept it from acting.
//   compact   it acted: the context before, the floor it reckoned with and where that came from, and what the
//             engine reported back. A compaction that threw carries `errKind`, one word for the kind of failure.
//   end       the session ending, with the reason (`clear` shows a /clear).
// No text of a prompt, an answer or a summary is ever written: counts, kinds and ids only.
//
// SWITCH: <root>/state/compaction-mode (`fleet compaction shadow|live|off`). No file = shadow: it observes and
// writes numbers, and compacts nothing. `off` = nothing is written. `live` = it acts in every session;
// `live alpha beta` = only in the sessions with those roster keys (sessions.tsv names each key's transcript; a
// session it cannot place stays shadow). Any other word reads as shadow. The feature must also be on
// (<root>/features), and the mod's own `off` turns this off too.
// GUARDS, each checked at the idle moment; any one stands it down:
//   late    the timer fired more than 5 minutes after it was due (the machine slept): the cache is cold by then
//   ttl     the last turn wrote the 5-minute cache only: that cache is long gone at fifty minutes
//   hold    a file <root>/state/compaction/hold/<roster key> or .../hold/all exists
//   small   the context is under 75k above the session's floor: compacting would cost more than it saves. The
//           floor is the context of the first response after the transcript's last compaction; the ledger's own
//           figure stands in when the transcript gives none (200k when neither does).
//   cap     six of these compactions already today (UTC) in this session
// The engine's own compaction is never deferred or vetoed.
//
// NO tool.call HOOK, as in register.ts. A subagent's turns are passed through unrecorded.

import type { Kit } from './paths'
import { root, isOff as modOff, features } from './paths'

export const IDLE_MS = 50 * 60 * 1000
export const LATE_MS = 5 * 60 * 1000
export const MARGIN_TOKENS = 75000
export const DEFAULT_FLOOR = 200000
export const DAILY_CAP = 6
// What the summary must carry. Typed-after-/compact text: it steers the engine's own prompt.
export const INSTRUCTIONS =
  'Keep exactly, word for word where they are short: this session\'s name and role; every open hold, wait and queue id (w and a number) ' +
  'with what it waits on; pull request numbers with their state; the worktree path and branch in use; anything promised to the person ' +
  'this session works for, or to another session, and not yet done; every action that was refused or that is theirs alone to run, and ' +
  'that it stays so; what was just finished and what comes next. Keep times as written, with their time zone.'

async function dirs($: any, k: Kit) {
  const r = await root($, k)
  return { sw: r + '/state/compaction-mode', ledger: r + '/state/compaction/ledger', hold: r + '/state/compaction/hold', sessions: r + '/sessions.tsv' }
}

// The switch as read now: off, or the roster keys it is live for ('*' = every session), or neither (shadow).
async function readSwitch($: any, k: Kit): Promise<{ off: boolean; live: string[] }> {
  try {
    if (await modOff($, k)) return { off: true, live: [] }
    if (!(await features($, k)).has('compaction')) return { off: true, live: [] }
    const d = await dirs($, k)
    if (!(await $.fs.exists(d.sw))) return { off: false, live: [] }
    const w = String(await $.fs.read(d.sw)).trim().split(/\s+/).filter(Boolean)
    if (w[0] === 'off' && w.length === 1) return { off: true, live: [] }
    if (w[0] !== 'live') return { off: false, live: [] }
    const keys = w.slice(1)
    return { off: false, live: keys.length ? (keys.every(x => /^[a-z][a-z0-9-]{1,30}$/.test(x)) ? keys : []) : ['*'] }
  } catch {
    return { off: true, live: [] }
  }
}
async function isOff($: any, k: Kit): Promise<boolean> { return (await readSwitch($, k)).off }

// This session's roster key, from the row of sessions.tsv whose transcript carries its id. '' when none does.
async function memberKey($: any, k: Kit): Promise<string> {
  try {
    const sid = String(await $.session.id())
    if (!/^[0-9a-f-]{36}$/.test(sid)) return ''
    for (const l of String(await $.fs.read((await dirs($, k)).sessions)).split('\n')) {
      const c = l.split('\t')
      const key = c[0] ?? '', tx = c[1] ?? ''
      if (/^[a-z][a-z0-9-]{1,30}$/.test(key) && tx.endsWith('/' + sid + '.jsonl')) return key
    }
  } catch {}
  return ''
}

// From the session's own ledger: the context right after its latest compaction (a fall of 30% and 50k between
// two turn rows), and how many of these compactions it has made today (UTC).
async function history($: any, k: Kit): Promise<{ floor: number; today: number }> {
  let floor = DEFAULT_FLOOR, today = 0
  try {
    const sid = String(await $.session.id()).slice(0, 8)
    if (!/^[0-9a-f]{8}$/.test(sid)) return { floor, today }
    const day = new Date(await $.clock.now()).toISOString().slice(0, 10)
    let prev: number | null = null
    for (const l of String(await $.fs.read((await dirs($, k)).ledger + '/' + sid + '.jsonl')).split('\n').slice(-1500)) {
      if (!l) continue
      let o: any
      try { o = JSON.parse(l) } catch { continue }
      if (o?.kind === 'compact' && String(o.t).slice(0, 10) === day && !o.skip && !o.err) today += 1
      if (o?.kind !== 'turn' || typeof o.tokens !== 'number') continue
      if (prev !== null && o.tokens <= prev * 0.7 && prev - o.tokens >= 50000) floor = o.tokens
      prev = o.tokens
    }
  } catch {}
  return { floor, today }
}

// The context (input + cache read + cache write) of the first main-session response after the transcript's last
// compaction boundary; when that compaction has had no response yet, the same for the one before. Prints 0 when
// the transcript holds neither. Numbers only.
export const FLOOR_PY = [
  'import json,sys',
  'b=0;f=0;g=0',
  'for l in open(sys.argv[1],errors="replace"):',
  ' if \'"compact_boundary"\' in l:',
  '  try:o=json.loads(l)',
  '  except ValueError:continue',
  '  if o.get("type")=="system" and o.get("subtype")=="compact_boundary":',
  '   g=f or g;b=1;f=0',
  ' elif b and not f and \'"usage"\' in l:',
  '  try:o=json.loads(l)',
  '  except ValueError:continue',
  '  m=o.get("message") or {};u=m.get("usage") or {}',
  '  if o.get("type")!="assistant" or o.get("isSidechain") or m.get("model")=="<synthetic>":continue',
  '  f=(u.get("input_tokens") or 0)+(u.get("cache_read_input_tokens") or 0)+(u.get("cache_creation_input_tokens") or 0)',
  'print(f or g)',
].join('\n')
async function measuredFloor($: any): Promise<number | null> {
  try {
    const sid = String(await $.session.id())
    if (!/^[0-9a-f-]{36}$/.test(sid)) return null
    const r = await $.process.run(['/bin/sh', '-c', 'f=$(ls "$HOME"/.claude/projects/*/"$1".jsonl 2>/dev/null | head -1); [ -n "$f" ] && python3 -I -c "$2" "$f"', 'sh', sid, FLOOR_PY], { timeoutMs: 20000 })
    const s = String(r?.stdout ?? '').trim()
    const n = /^[0-9]{1,7}$/.test(s) ? Number(s) : 0
    return n >= 20000 ? n : null
  } catch {
    return null
  }
}

// What kind of failure a thrown compaction was, as one short word: never its message.
export function errKind(x: any): string {
  try {
    const m = String(x?.message ?? x ?? '').toLowerCase()
    for (const [w, re] of [['timeout', /timed? ?out/], ['overloaded', /overload|529/], ['rate', /rate.?limit|429/], ['abort', /abort|cancel/], ['busy', /busy|in progress|already/], ['long', /too long|too large|context/]] as const) if (re.test(m)) return w
  } catch {}
  return 'other'
}

// Numbers and short words only: a string over 40 characters is replaced by its length.
export function plain(o: unknown): unknown {
  try {
    return JSON.parse(JSON.stringify(o ?? null, (_k, v) => (typeof v === 'string' && v.length > 40 ? v.length : v)))
  } catch {
    return null
  }
}

async function row($: any, k: Kit, kind: string, o: Record<string, unknown>): Promise<void> {
  try {
    const sid = String(await $.session.id()).slice(0, 8)
    if (!/^[0-9a-f]{8}$/.test(sid)) return
    const line = JSON.stringify({ t: new Date().toISOString(), sid, kind, ...o })
    await $.process.run(['/bin/sh', '-c', 'mkdir -p "$2" && printf "%s\\n" "$1" >> "$2/$3.jsonl"', 'sh', line, (await dirs($, k)).ledger, sid], { timeoutMs: 5000 })
  } catch {}
}

async function fill($: any): Promise<{ tokens: number | null; window: number | null; model: string }> {
  let tokens: number | null = null, window: number | null = null, model = ''
  try { const u = await $.session.usage(); tokens = u?.context?.tokens ?? null; window = u?.context?.window ?? null } catch {}
  try { model = String(await $.session.model()) } catch {}
  return { tokens, window, model }
}

export type CompactionState = { wake: string; lastEnd: number; turns: number; timer: { cancel: () => void } | null; seq: number; endClock: number; lastUsage: any }

// The first guard that stands it down, or '' to act.
async function standDown($: any, k: Kit, st: CompactionState, key: string, tokens: number | null, h: { floor: number; today: number }): Promise<string> {
  try {
    const late = (await $.clock.now()) - st.endClock - IDLE_MS
    if (!st.endClock || late > LATE_MS) return 'late'
    const u = st.lastUsage ?? {}
    if (Number(u.ephemeral_5m_input_tokens ?? 0) > 0 && Number(u.ephemeral_1h_input_tokens ?? 0) === 0) return 'ttl'
    const hold = (await dirs($, k)).hold
    if ((await $.fs.exists(hold + '/all')) || (key && (await $.fs.exists(hold + '/' + key)))) return 'hold'
    if (typeof tokens !== 'number') return 'tokens'
    if (tokens - h.floor < MARGIN_TOKENS) return 'small'
    if (h.today >= DAILY_CAP) return 'cap'
    return ''
  } catch {
    return 'error'
  }
}

// The idle-warm moment. `seq` is the turn it was armed after: a prompt since then has moved it on.
async function idle($: any, k: Kit, st: CompactionState, armedSeq: number): Promise<void> {
  try {
    if (st.seq !== armedSeq) return
    const sw = await readSwitch($, k)
    if (sw.off) return
    const f = await fill($)
    const key = sw.live.length ? await memberKey($, k) : ''
    const live = sw.live.includes('*') || (key !== '' && sw.live.includes(key))
    if (!live) { await row($, k, 'idle', { idleMs: IDLE_MS, ...f, would: 'T1' }); return }
    const h = await history($, k)
    const m = await measuredFloor($)
    const floorFrom = m !== null ? 'transcript' : 'ledger'
    if (m !== null) h.floor = m
    const stood = await standDown($, k, st, key, f.tokens, h)
    if (stood || st.seq !== armedSeq) { await row($, k, 'idle', { idleMs: IDLE_MS, ...f, would: 'T1', live: true, floor: h.floor, floorFrom, stood: stood || 'prompt' }); return }
    let res: any = null, err = '', kind = ''
    try { res = await $.session.compact({ instructions: INSTRUCTIONS }) } catch (x) { err = 'threw'; kind = errKind(x) }
    await row($, k, 'compact', { trigger: 'T1', ...f, floor: h.floor, floorFrom, tokensBefore: res?.tokensBefore ?? null, tokensAfter: res?.tokensAfter ?? null,
      skip: typeof res?.skip === 'string' ? res.skip.length : null, usage: plain(res?.usage), err, ...(kind ? { errKind: kind } : {}) })
  } catch {}
}

export function newCompactionState(): CompactionState {
  return { wake: '', lastEnd: 0, turns: 0, timer: null, seq: 0, endClock: 0, lastUsage: null }
}

// A prompt arrived (typed, a peer's, a notice, a plugin's): the idle timer is off, and the first one since the
// last turn ended is what woke the session. Reads the origin kind only.
export function seePrompt(st: CompactionState, e: any): void {
  try {
    st.seq += 1
    if (st.timer) { st.timer.cancel(); st.timer = null }
    if (!st.wake) st.wake = String(e?.origin?.kind ?? 'none')
  } catch {}
}

// A turn ended, with `r` what the engine answered. A subagent's turn is not recorded.
export async function seeTurn($: any, k: Kit, st: CompactionState, e: any, r: any): Promise<void> {
  try {
    if (e?.agentId || (await isOff($, k))) return
    const now = Date.now()
    st.turns += 1
    await row($, k, 'turn', { n: st.turns, wake: st.wake || 'none', gapMs: st.lastEnd ? now - st.lastEnd : null, reason: String(e?.reason ?? ''), ...(await fill($)), usage: plain(r?.usage) })
    st.wake = ''; st.lastEnd = now
    st.lastUsage = plain(r?.usage)
    try { st.endClock = await $.clock.now() } catch { st.endClock = 0 }
    if (st.timer) st.timer.cancel()
    const armed = st.seq
    st.timer = $.clock.after(IDLE_MS, () => { void idle($, k, st, armed) })
  } catch {}
}

// The session is ending; `clear` is a /clear, after which the process goes on under a new session id.
export async function seeEnd($: any, k: Kit, st: CompactionState, e: any): Promise<void> {
  try {
    if (!(await isOff($, k))) await row($, k, 'end', { reason: String(e?.reason ?? ''), turns: st.turns })
    if (st.timer) { st.timer.cancel(); st.timer = null }
  } catch {}
}
