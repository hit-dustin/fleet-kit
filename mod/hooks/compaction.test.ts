import { test, expect } from 'claude-code/testing'
import { plain, IDLE_MS, LATE_MS, MARGIN_TOKENS, DEFAULT_FLOOR, DAILY_CAP, INSTRUCTIONS, FLOOR_PY, errKind } from './compaction'
import { HOME_SH, KIT_DIR } from './paths'

// The mod under test is the whole plugin (the harness loads hooks/register.ts above this file's stubs): the
// observers are reached through its real hooks.
const HOME = '/Users/kit'
const ROOT = HOME + '/' + KIT_DIR
const LEDGER = ROOT + '/state/compaction/ledger'
const T0 = Date.UTC(2026, 10, 26, 12, 0, 0)
type Opts = { features?: string; modMode?: string; switch?: string; tokens?: number; turnUsage?: object; compact?: object; compactThrows?: boolean;
  compactThrowsMsg?: string; floorOut?: string; sessions?: string; holds?: string[]; ledger?: string }
// `fire` runs an armed timer by hand; `rows` are the ledger lines it wrote.
function world(on: any, opts: Opts = {}) {
  const w = { rows: [] as any[], files: [] as string[], timers: [] as { ms: number; fire: () => void }[], other: [] as string[][], floorCalls: [] as string[][],
    compacts: [] as any[], now: T0, sid: 'abcdef12-0000-0000-0000-000000000000' }
  const sessions = opts.sessions ?? ('alpha\t/x/11111111-0000-0000-0000-000000000000.jsonl\nbeta\t/x/' + w.sid + '.jsonl\n')
  const files: Record<string, string | undefined> = {
    [ROOT + '/features']: opts.features ?? 'compaction\n',
    [ROOT + '/state/mod-mode']: opts.modMode,
    [ROOT + '/state/compaction-mode']: opts.switch,
    [ROOT + '/sessions.tsv']: sessions,
    [LEDGER + '/abcdef12.jsonl']: opts.ledger,
  }
  for (const h of opts.holds ?? []) files[ROOT + '/state/compaction/hold/' + h] = ''
  on('clock.now', () => ({ value: w.now }))
  on('session.id', () => ({ value: w.sid }))
  on('session.cwd', () => ({ value: HOME + '/fleet/beta' }))
  on('ui.toast', () => ({ value: undefined }))
  on('session.model', () => ({ value: 'claude-opus-5-5' }))
  on('session.usage', () => ({ value: { startedAt: 0, context: { tokens: opts.tokens ?? 300000, window: 1000000, percent: 30 }, rateLimits: [] } }))
  on('fs.exists', (_$: any, e: any) => ({ value: files[String(e?.path ?? '')] !== undefined }))
  on('fs.read', (_$: any, e: any) => {
    const v = files[String(e?.path ?? '')]
    if (v === undefined) throw new Error('ENOENT')
    return { value: v }
  })
  on('process.run', (_$: any, e: any) => {
    const argv = [...e.argv]
    if (argv[0] === '/bin/sh') {
      const sh = String(argv[2] ?? '')
      if (sh === HOME_SH) return { value: { exitCode: 0, stdout: HOME, stderr: '' } }
      if (sh.includes('python3 -I -c')) { w.floorCalls.push(argv); return { value: { exitCode: 0, stdout: opts.floorOut ?? '', stderr: '' } } }
      if (sh.startsWith('mkdir -p')) { w.rows.push(JSON.parse(String(argv[4]))); w.files.push(argv[5] + '/' + argv[6] + '.jsonl') }
    } else w.other.push(argv)
    return { value: { exitCode: 0, stdout: '', stderr: '' } }
  })
  on('clock.after', (_$: any, e: any) => new Promise(res => { w.timers.push({ ms: Number(e?.ms), fire: () => res({ value: null }) }) }))
  on('prompt.submit', (_$: any, e: any) => ({ text: e.text, context: e.context ?? [] }))
  on('turn.complete', () => ({ text: 'ok', usage: opts.turnUsage ?? { input_tokens: 5, output_tokens: 7 } }))
  on('session.compact', (_$: any, e: any) => {
    w.compacts.push(e)
    if (opts.compactThrows) throw new Error(opts.compactThrowsMsg ?? 'compaction failed with a long message that must not be written')
    return (opts.compact ?? { messages: [{ role: 'user', text: 'a summary that is long enough to be replaced by its length', toolUses: [] }], tokensBefore: 300000, tokensAfter: 21000,
      usage: { input_tokens: 9000, cache_read_input_tokens: 0, cache_creation_input_tokens: 0, output_tokens: 900 } }) as any
  })
  on('session.end', (_$: any, e: any) => ({ sessionId: e.sessionId }))
  return w
}
const done = (agentId?: string) => ({ answer: 'ok', reason: 'answer', durationMs: 1, isAborted: false, turnId: 't', agentId }) as any
const wait = () => new Promise(r => (globalThis as any).setTimeout(r, 30))
const kinds = (w: any) => w.rows.map((r: any) => r.kind)

test('a main-session turn writes one row to the kit\'s ledger: wake kind, context fill, model, usage as numbers', async ($, on) => {
  const w = world(on)
  const p: any = await $.prompt.submit({ text: 'hello there', origin: { kind: 'bridge' } } as any)
  expect(p.text).toBe('hello there')                       // the prompt is untouched
  const r: any = await $.turn.complete(done())
  expect(r.text).toBe('ok')                                // and so is the turn's result
  expect(w.rows.length).toBe(1)
  const row = w.rows[0]
  expect([row.kind, row.sid, row.n, row.wake, row.gapMs, row.tokens, row.window, row.model]).toEqual(['turn', 'abcdef12', 1, 'bridge', null, 300000, 1000000, 'claude-opus-5-5'])
  expect(row.usage).toEqual({ input_tokens: 5, output_tokens: 7 })
  expect(w.files[0]).toBe(LEDGER + '/abcdef12.jsonl')
  expect(JSON.stringify(row)).not.toContain('hello')       // no prompt text in the ledger
})
test('a subagent\'s turn writes nothing and arms no timer', async ($, on) => {
  const w = world(on)
  await $.turn.complete(done('agent-1'))
  expect(w.rows.length).toBe(0)
  expect(w.timers.length).toBe(0)
})
test('shadow (no switch file): the timer is armed for 50 minutes and writes the would-act row; nothing is compacted', async ($, on) => {
  const w = world(on, { tokens: 333000 })
  await $.turn.complete(done())
  expect(w.timers.map(t => t.ms)).toEqual([IDLE_MS])
  expect(IDLE_MS).toBe(3000000)
  w.timers[0]!.fire(); await wait()
  const idle = w.rows.filter(r => r.kind === 'idle')
  expect(idle.length).toBe(1)
  expect([idle[0].tokens, idle[0].would, idle[0].idleMs, idle[0].live]).toEqual([333000, 'T1', IDLE_MS, undefined])
  expect(w.compacts.length).toBe(0)
  expect(w.other.length).toBe(0)                           // it ran nothing else
})
test('a prompt before the timer fires moves it on: the late firing writes nothing', async ($, on) => {
  const w = world(on, { switch: 'live' })
  await $.turn.complete(done())
  await $.prompt.submit({ text: 'next', origin: { kind: 'composer' } } as any)
  w.timers[0]!.fire(); await wait()
  expect(kinds(w)).toEqual(['turn'])
  expect(w.compacts.length).toBe(0)
})
test('live: fifty idle minutes later it compacts once with the kit\'s instructions and records what the engine reported', async ($, on) => {
  const w = world(on, { switch: 'live\n', floorOut: '150000' })
  await $.turn.complete(done())
  w.timers[0]!.fire(); await wait()
  expect(w.compacts.length).toBe(1)
  expect(w.compacts[0].instructions).toBe(INSTRUCTIONS)
  expect(kinds(w)).toEqual(['turn', 'compact'])
  const c = w.rows[1]
  expect([c.trigger, c.floor, c.floorFrom, c.tokensBefore, c.tokensAfter, c.err]).toEqual(['T1', 150000, 'transcript', 300000, 21000, ''])
  const fc = w.floorCalls[0] ?? []
  expect(fc[fc.length - 1]).toBe(FLOOR_PY)
})
test('live, guards: late, a 5-minute cache, a hold, a small context and the daily cap each stand it down, and say which', async ($, on) => {
  const w = world(on, { switch: 'live', tokens: 250000 })      // 250k against the 200k default floor: under the margin
  await $.turn.complete(done())
  w.timers[0]!.fire(); await wait()
  const idle = w.rows.filter(r => r.kind === 'idle')[0]
  expect([idle.stood, idle.live, idle.floor, idle.floorFrom]).toEqual(['small', true, DEFAULT_FLOOR, 'ledger'])
  expect(DEFAULT_FLOOR + MARGIN_TOKENS > 250000).toBe(true)
  expect(w.compacts.length).toBe(0)
})
test('live, guard late: a timer that fires more than five minutes after it was due does nothing', async ($, on) => {
  const w = world(on, { switch: 'live' })
  await $.turn.complete(done())
  w.now += IDLE_MS + LATE_MS + 1000
  w.timers[0]!.fire(); await wait()
  expect(w.rows.filter(r => r.kind === 'idle')[0]!.stood).toBe('late')
  expect(w.compacts.length).toBe(0)
})
test('live, guard ttl: a last turn that wrote only the 5-minute cache stands it down', async ($, on) => {
  const w = world(on, { switch: 'live', turnUsage: { input_tokens: 5, ephemeral_5m_input_tokens: 900, ephemeral_1h_input_tokens: 0 } })
  await $.turn.complete(done())
  w.timers[0]!.fire(); await wait()
  expect(w.rows.filter(r => r.kind === 'idle')[0]!.stood).toBe('ttl')
})
test('live, guard hold: a hold file for every session, or for this session\'s roster key, stands it down', async ($, on) => {
  const w = world(on, { switch: 'live', holds: ['beta'] })
  await $.turn.complete(done())
  w.timers[0]!.fire(); await wait()
  expect(w.rows.filter(r => r.kind === 'idle')[0]!.stood).toBe('hold')
  expect(w.compacts.length).toBe(0)
})
test('live, guard cap: six compactions already today in this session stand it down', async ($, on) => {
  const day = new Date(T0).toISOString().slice(0, 10)
  const ledger = Array.from({ length: DAILY_CAP }, (_, i) => JSON.stringify({ t: day + 'T0' + i + ':00:00.000Z', kind: 'compact' })).join('\n')
  const w = world(on, { switch: 'live', ledger, floorOut: '100000' })
  await $.turn.complete(done())
  w.timers[0]!.fire(); await wait()
  expect(w.rows.filter(r => r.kind === 'idle')[0]!.stood).toBe('cap')
})
test('live for named roster keys: it acts in a session with one of the keys and stays shadow in the rest', async ($, on) => {
  const w = world(on, { switch: 'live beta', floorOut: '150000' })
  await $.turn.complete(done())
  w.timers[0]!.fire(); await wait()
  expect(w.compacts.length).toBe(1)
})
test('live for another key only: this session stays shadow', async ($, on) => {
  const w = world(on, { switch: 'live alpha', floorOut: '150000' })
  await $.turn.complete(done())
  w.timers[0]!.fire(); await wait()
  expect(w.compacts.length).toBe(0)
  expect(w.rows.filter(r => r.kind === 'idle')[0]!.live).toBe(undefined)
})
test('a compaction that throws is recorded by its kind, never its message', async ($, on) => {
  const w = world(on, { switch: 'live', floorOut: '150000', compactThrows: true, compactThrowsMsg: 'Request timed out after 600000 ms while summarising secret text' })
  await $.turn.complete(done())
  w.timers[0]!.fire(); await wait()
  const c = w.rows.filter(r => r.kind === 'compact')[0]
  expect(c.err).toBe('threw')
  expect(/^[a-z]{3,10}$/.test(c.errKind)).toBe(true)       // one word; which word depends on what the engine throws on
  expect(JSON.stringify(c)).not.toContain('secret')
  expect(JSON.stringify(c)).not.toContain('summaris')
})
test('the feature off, the switch off or the whole mod off: no row, no timer', async ($, on) => {
  const w = world(on, { features: 'queue\n' })
  await $.prompt.submit({ text: 'x', origin: { kind: 'composer' } } as any)
  await $.turn.complete(done())
  await $.session.end({ sessionId: w.sid, reason: 'exit' } as any)
  expect(w.rows.length).toBe(0)
  expect(w.timers.length).toBe(0)
})
test('the switch off: no row, no timer', async ($, on) => {
  const w = world(on, { switch: 'off' })
  await $.turn.complete(done())
  expect(w.rows.length).toBe(0)
  expect(w.timers.length).toBe(0)
})
test('the whole mod off: no row, no timer', async ($, on) => {
  const w = world(on, { modMode: 'off', switch: 'live' })
  await $.turn.complete(done())
  expect(w.rows.length).toBe(0)
  expect(w.timers.length).toBe(0)
})
test('the session ending writes its row with the reason', async ($, on) => {
  const w = world(on)
  await $.turn.complete(done())
  await $.session.end({ sessionId: w.sid, reason: 'clear' } as any)
  expect(kinds(w)).toEqual(['turn', 'end'])
  expect([w.rows[1].reason, w.rows[1].turns]).toEqual(['clear', 1])
})
test('errKind is one short word; plain replaces any long string by its length', () => {
  expect([errKind(new Error('Request timed out')), errKind(new Error('529 overloaded')), errKind('rate limit hit'), errKind(null)]).toEqual(['timeout', 'overloaded', 'rate', 'other'])
  expect(plain({ a: 1, b: 'short', c: 'x'.repeat(41) })).toEqual({ a: 1, b: 'short', c: 41 })
})
test('the instructions ask for queue ids and time zones, and name no one', () => {
  expect(INSTRUCTIONS.includes('queue id')).toBe(true)
  expect(INSTRUCTIONS.includes('time zone')).toBe(true)
  // No proper name: every capital letter in the text starts a sentence.
  expect(/[^.;:] [A-Z]/.test(INSTRUCTIONS)).toBe(false)
})
