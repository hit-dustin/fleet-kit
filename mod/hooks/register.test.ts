import { test, expect } from 'claude-code/testing'
import { register, VERSION, PAGE, RUN, VERBS, HIS, RUN_USAGE, broke, WAKE_MS, FRESH_MS, listing, shown, byHand, bangGone, BANG_END, bangHint } from './register'
import { HOME_SH, KIT_DIR } from './paths'

// The world beneath the mod: a home, the kit's files, process.run (recorded), the clock, toasts.
const HOME = '/Users/kit'
const ROOT = HOME + '/' + KIT_DIR
const SID = 'abcdef12-0000-0000-0000-000000000000'
type Run = { argv: string[]; stdin: string }
type Opts = { features?: string; modMode?: string; config?: object; queue?: object; queueExit?: number; runOut?: object; runRaw?: string;
  runThrows?: boolean; noHint?: boolean; noTimer?: boolean; noClock?: boolean; noHome?: boolean }
function world(on: any, opts: Opts = {}) {
  const w = { runs: [] as Run[], logs: [] as string[], logFiles: [] as string[], ledger: [] as any[], toasts: [] as string[], commands: [] as any[],
    prompts: [] as any[], wakes: [] as number[], timers: [] as number[], now: 1797440000000, reads: [] as string[], cwd: HOME + '/fleet/alpha' }
  const files: Record<string, string | undefined> = {
    [ROOT + '/features']: opts.features ?? 'queue\nrunner\ncompaction\n',
    [ROOT + '/state/mod-mode']: opts.modMode,
    [ROOT + '/config.json']: opts.config === undefined ? undefined : JSON.stringify(opts.config),
  }
  const ok = { value: { exitCode: 0, stdout: '', stderr: '' } }
  on('clock.now', () => { if (opts.noClock) throw new Error('no clock here'); return { value: w.now } })
  on('session.id', () => ({ value: SID }))
  on('session.cwd', () => ({ value: w.cwd }))
  on('fs.exists', (_$: any, e: any) => ({ value: files[String(e?.path ?? '')] !== undefined }))
  on('fs.read', (_$: any, e: any) => { w.reads.push(String(e?.path ?? '')); return { value: files[String(e?.path ?? '')] ?? '' } })
  on('ui.toast', (_$: any, e: any) => { w.toasts.push(String(e.text ?? e)); return { value: undefined } })
  on('process.run', (_$: any, e: any) => {
    const argv = [...e.argv]
    if (argv[0] === '/bin/sh') {
      const sh = String(argv[2] ?? '')
      if (sh === HOME_SH) return { value: { exitCode: 0, stdout: opts.noHome ? '' : HOME, stderr: '' } }
      if (sh.startsWith('printf "%s')) { w.logs.push(String(argv[4] ?? '')); w.logFiles.push(String(argv[5] ?? '')) }
      else if (sh.startsWith('mkdir -p')) w.ledger.push(JSON.parse(String(argv[4])))
      return ok
    }
    w.runs.push({ argv, stdin: String(e.init?.stdin ?? '') })
    if (argv.some((a: string) => a.endsWith('/lib/waiting.py'))) {
      return { value: { exitCode: opts.queueExit ?? 0, stdout: JSON.stringify(opts.queue ?? { decisions: [] }), stderr: '' } }
    }
    if (argv.some((a: string) => a.endsWith('/lib/runner.py'))) {
      if (opts.runThrows) throw new Error('spawn python3 ENOENT')
      if (opts.runRaw !== undefined) return { value: { exitCode: 1, stdout: opts.runRaw, stderr: '' } }
      return { value: { exitCode: 0, stdout: JSON.stringify(opts.runOut ?? { decision: 'queued', wid: 'w101', ran: false, note: 'shadow: would run queued w101; nothing ran' }), stderr: '' } }
    }
    return ok
  })
  on('command.register', (_$: any, e: any) => {
    const c = e.command ?? e
    if (opts.noHint && c.argumentHint !== undefined) throw new Error('unknown key argumentHint')
    w.commands.push(c); return { value: { command: String(c.name) } }
  })
  on('command.run', () => ({ text: 'from core' }))
  on('session.usage', () => ({ value: { startedAt: 0, context: { tokens: 123456, window: 1000000, percent: 12 }, rateLimits: [] } }))
  on('session.model', () => ({ value: 'claude-opus-5-5' }))
  // held: a timer's callback runs only when this resolves. The short timer of `/fleet-run` (WAKE_MS) is let go at once.
  on('clock.after', (_$: any, e: any) => new Promise((res, rej) => {
    const ms = Number(e?.ms)
    if (ms !== WAKE_MS) w.timers.push(ms)
    else if (opts.noTimer) rej(new Error('no timers here'))
    else { w.wakes.push(ms); res({ value: null }) }
  }))
  on('session.compact', () => ({ messages: [], tokensBefore: 400000, tokensAfter: 20000 }))
  on('session.end', (_$: any, e: any) => ({ sessionId: e.sessionId }))
  on('session.start', (_$: any, e: any) => ({ cwd: e.cwd }))
  on('turn.complete', () => ({ text: 'ok' }))
  on('prompt.submit', (_$: any, e: any) => { w.prompts.push(e); return { text: e.text, context: e.context ?? [] } })
  return w
}
const runners = (w: any) => w.runs.filter((r: Run) => r.argv.some(a => a.endsWith('/lib/runner.py')))
const waits = (w: any) => w.runs.filter((r: Run) => r.argv.some(a => a.endsWith('/lib/waiting.py')))
// A prompt the mod submits is not awaited by its hook: give it turns of the loop to arrive, or to not arrive.
const later = (ms: number) => new Promise(r => (globalThis as any).setTimeout(r, ms))
const settle = async (w: any, want = 1) => { for (let i = 0; i < 20 && w.prompts.length < want; i++) await later(10) }
const runLogs = (w: any, part: string) => w.logs.filter((l: string) => l.split('\t')[2] === 'fleet-run' && l.includes(part)).length

const RAN = { decision: 'queued', wid: 'w101', ran: true, exit: 0, note: 'ran 1 of 1', output: '[w101] $ bash ~/x.sh\ndry run passed\n[w101] exit 0\nran 1 of 1' }
const Q = {
  decisions: [
    { id: 'w5', ts: '2026-12-01T00:00:00Z', day: '12-01', from: 'alpha', state: 'open', what: 'A question with no command', cmd: '' },
    { id: 'w7', ts: '2026-12-10T20:00:00Z', day: '12-11', from: 'beta', state: 'open', what: 'Older patch ' + 'x'.repeat(300), cmd: '! bash ~/p/apply.sh' },
    { id: 'w9', ts: '2026-12-16T09:09:00Z', day: '12-16', from: 'alpha', state: 'open', what: 'Newer item', cmd: 'bash ~/q.sh' },
    { id: 'w3', ts: '2026-11-01T00:00:00Z', day: '11-01', from: 'beta', state: 'done', what: 'closed one', cmd: 'bash ~/old.sh' },
  ],
}
// `cold` sends a command as the first thing in a fresh load of the mod. `warm` sends a message first, as a person
// would have typed something earlier in the session, which lifts the fresh-load guard (FRESH_MS); it runs nothing.
const cold = ($: any, command: string, args: string, origin?: object) => $.command.run({ command, args, ...(origin ? { origin } : {}) } as any) as Promise<any>
const warm = async ($: any, command: string, args: string, origin: object | undefined = { kind: 'composer' }) => {
  await $.prompt.submit({ text: 'hello', origin: { kind: 'composer' } } as any)
  return cold($, command, args, origin)
}

test('no tool.call hook is registered, and the hooked events are the six expected', () => {
  const events: string[] = []
  const rec: any = (ev: string) => { events.push(ev); return { catch: () => undefined } }
  register(rec, {} as any)
  expect(events.includes('tool.call')).toBe(false)
  // command.run five times: `/w`, and one hook for each of the four `/fleet-…` commands
  expect(events.sort()).toEqual(['command.run', 'command.run', 'command.run', 'command.run', 'command.run', 'prompt.submit', 'session.end', 'session.start', 'turn.complete'])
})

test('session start with the queue on: the four commands, each with its hint and a description, none immediate; no /w without a page', async ($, on) => {
  const w = world(on)
  await $.session.start({ cwd: HOME + '/fleet' } as any)
  expect(w.commands.map((c: any) => c.name)).toEqual(['fleet-run', 'fleet-show', 'fleet-check', 'fleet-revert'])
  for (const v of VERBS) {
    const c = w.commands.find((x: any) => x.name === v.command)
    expect(v.command).toBe('fleet-' + v.verb)
    expect(c.argumentHint).toBe(v.hint)
    expect(c.immediate).toBe(undefined)
    expect(String(c.description).length > 10).toBe(true)
  }
})
test('session start: a page in config.json adds /w, first; a build that refuses the hint still gets the commands', async ($, on) => {
  const w = world(on, { config: { page_url: 'https://example.com/page' }, noHint: true })
  await $.session.start({ cwd: HOME + '/fleet' } as any)
  expect(w.commands.map((c: any) => c.name)).toEqual([PAGE.command, RUN.command, 'fleet-show', 'fleet-check', 'fleet-revert'])
  for (const c of w.commands.slice(1)) expect(c.argumentHint).toBe(undefined)
})
test('session start without the queue feature, or with the mod off, registers nothing', async ($, on) => {
  const w = world(on, { features: 'compaction\n' })
  await $.session.start({ cwd: HOME + '/fleet' } as any)
  expect(w.commands.length).toBe(0)
})
test('the mod off: nothing is registered and every command passes through', async ($, on) => {
  const w = world(on, { modMode: 'off', queue: Q, config: { page_url: 'https://example.com/page' } })
  await $.session.start({ cwd: HOME + '/fleet' } as any)
  expect(w.commands.length).toBe(0)
  for (const v of VERBS) expect((await warm($, v.command, 'w9')).text).toBe('from core')
  expect((await cold($, PAGE.command, '')).text).toBe('from core')
  expect(w.runs.length).toBe(0)
})
test('the queue feature off: the four commands pass through to what is beneath', async ($, on) => {
  const w = world(on, { features: 'compaction\n', queue: Q })
  for (const v of VERBS) expect((await warm($, v.command, 'w9')).text).toBe('from core')
  expect(w.runs.length).toBe(0)
})
test('a home that cannot be read reads as off: commands and prompts pass through, nothing throws', async ($, on) => {
  const w = world(on, { noHome: true, queue: Q })
  await $.session.start({ cwd: HOME + '/fleet' } as any)
  expect(w.commands.length).toBe(0)
  expect((await warm($, 'fleet-run', 'w9')).text).toBe('from core')
  const p: any = await $.prompt.submit({ text: '! w9', origin: { kind: 'bridge' } } as any)
  expect(p.context).toEqual([])
  expect(w.runs.length).toBe(0)
})

test('only a person\'s own typing is answered; every other stamp, and none, is refused before anything is read or run', async ($, on) => {
  const w = world(on, { runOut: RAN, queue: Q })
  expect([...HIS].sort()).toEqual(['bridge', 'composer'])
  const kinds = ['sdk', 'scheduled-trigger', 'peer', 'peer-send-message', 'task-notification', 'plugin', 'unclassified', 'channel',
    'coordinator', 'auto-continuation', 'observer', 'Composer', 'bridge ', '']
  for (const v of VERBS) {
    for (const kind of kinds) {
      for (const args of ['w101', '']) {
        const r = await warm($, v.command, args, { kind })
        expect(r.text.includes('did NOT run')).toBe(true)
        expect(r.text.includes('Nothing ran')).toBe(true)
        expect(r.isTextDisplayOnly).toBe(undefined)
        expect(r.context).toBe(undefined)
      }
    }
    const none = await cold($, v.command, 'w101')          // no stamp at all
    expect(none.text.includes('did NOT run')).toBe(true)
  }
  await later(40)
  expect(w.runs.length).toBe(0)
  expect(runLogs(w, 'refused: from sdk')).toBe(8)
})

test('/fleet-run w101 at the terminal: the runner gets the ids, the person reads the output, the model gets one prompt', async ($, on) => {
  const w = world(on, { runOut: RAN, config: { owner: 'Sam' } })
  const r = await warm($, 'fleet-run', ' w101 ')
  expect(runners(w).length).toBe(1)
  expect(runners(w)[0].argv).toEqual(['python3', '-I', ROOT + '/lib/runner.py'])
  expect(JSON.parse(runners(w)[0].stdin)).toEqual({ text: '! w101', session: SID, cwd: HOME + '/fleet/alpha' })
  expect(r.text).toBe(RAN.output)
  expect(r.isTextDisplayOnly).toBe(true)
  expect(r.context.length).toBe(1)
  for (const part of ['Sam ran `/fleet-run w101`', 'typed at the terminal', 'item w101', 'exit 0', 'Do not run it again']) expect(r.context[0].includes(part)).toBe(true)
  expect(r.context[0].includes('dry run passed')).toBe(false)
  await settle(w, 2)
  expect(w.prompts.length).toBe(2)                      // the warm-up message, then the mod's own
  for (const part of ['`/fleet-run w101`', 'exit 0', 'do not run it again', 'dry run passed']) expect(String(w.prompts[1].text).includes(part)).toBe(true)
  expect(w.wakes).toEqual([WAKE_MS])                    // sent by a timer after the command returned, never from inside its hook
  expect(waits(w).length).toBe(0)
  expect(runLogs(w, 'composer queued w101 ran exit 0')).toBe(1)
})
test('/fleet-run from the Claude app, several ids in one line; with no owner in config the sentence says "The owner"', async ($, on) => {
  const w = world(on, { runOut: { ...RAN, wid: 'w101,w102', note: 'ran 2 of 2' } })
  const r = await warm($, 'fleet-run', 'w101 w102', { kind: 'bridge' })
  expect(JSON.parse(runners(w)[0].stdin).text).toBe('! w101 w102')
  expect(r.context[0].startsWith('The owner ran `/fleet-run w101 w102` (sent from the Claude app)')).toBe(true)
  expect(r.context[0].includes('items w101, w102')).toBe(true)
})
test('/fleet-check and /fleet-revert: one line an id, each with the mode, in the order typed', async ($, on) => {
  const w = world(on, { runOut: { ...RAN, wid: 'w961:check' } })
  await warm($, 'fleet-check', 'w961 w962')
  await cold($, 'fleet-revert', 'w961', { kind: 'bridge' })
  expect(runners(w).map((r: Run) => JSON.parse(r.stdin).text)).toEqual(['! w961 --check\n! w962 --check', '! w961 --revert'])
  expect(runLogs(w, '/fleet-check composer queued')).toBe(1)
  expect(runLogs(w, '/fleet-revert bridge queued')).toBe(1)
})
test('what the runner refuses did NOT run and says why; shadow says so; no prompt is sent', async ($, on) => {
  const w = world(on, { runOut: { decision: 'refused', wid: 'w101', ran: false, note: 'w101 is closed' } })
  const r = await warm($, 'fleet-run', 'w101')
  expect(r.text).toBe('/fleet-run w101 did NOT run: w101 is closed.')
  expect(r.isTextDisplayOnly).toBe(undefined)           // the model reads the refusal too
  expect(r.context).toBe(undefined)
  await later(40)
  expect(w.prompts.length).toBe(1)                      // only the warm-up message
  expect(w.wakes.length).toBe(0)
})
test('a failing item is told with its exit code; one stopped at the time limit has none', async ($, on) => {
  const w = world(on, { runOut: { ...RAN, exit: 3, note: 'ran 1 of 1; stopped at w101 (exit 3)' } })
  const r = await warm($, 'fleet-run', 'w101')
  expect(r.context[0].includes('exit 3')).toBe(true)
  expect(runners(w).length).toBe(1)
})
test('an item stopped at the time limit has no exit code, and is told as stopped', async ($, on) => {
  world(on, { runOut: { ...RAN, exit: null, output: '', note: 'still running after 540s; killed' } })
  const r = await warm($, 'fleet-run', 'w101')
  expect(r.text).toBe('/fleet-run w101: stopped (still running after 540s; killed)')
  expect(r.context[0].includes('stopped (still running after 540s; killed)')).toBe(true)
})
test('a runner that cannot start, or answers with a traceback, never reads as "ran"', async ($, on) => {
  const w = world(on, { runThrows: true })
  const r = await warm($, 'fleet-run', 'w101')
  expect(r.text.includes('gave no answer')).toBe(true)
  expect(r.text.includes('log/runner.log')).toBe(true)
  expect(r.context).toBe(undefined)
  expect(w.toasts.length).toBe(1)
})
test('a traceback in place of the answer is "no answer" too', async ($, on) => {
  world(on, { runRaw: 'Traceback (most recent call last):\n  File ...' })
  const r = await warm($, 'fleet-check', 'w101')
  expect(r.text.includes('gave no answer')).toBe(true)
})
test('when the timer cannot be armed, the run is still told in the note and nothing throws', async ($, on) => {
  const w = world(on, { runOut: RAN, noTimer: true })
  const r = await warm($, 'fleet-run', 'w101')
  expect(r.text).toBe(RAN.output)
  expect(r.context.length).toBe(1)
  await later(60)
  expect(w.prompts.length).toBe(1)
})

test('the runner feature off: /fleet-run prints each command to run by hand; the runner is never asked', async ($, on) => {
  const w = world(on, { features: 'queue\n', queue: Q })
  const r = await warm($, 'fleet-run', 'w9 w5 w3 w77')
  expect(runners(w).length).toBe(0)
  expect(waits(w).length).toBe(1)
  expect(r.isTextDisplayOnly).toBe(true)
  expect(r.context).toBe(undefined)
  for (const part of ['Nothing ran', 'fleet feature on runner', 'w9  Newer item\n  ! bash ~/q.sh', 'w5 has no command', 'w3 is closed', 'w77 is not in the queue']) expect(r.text.includes(part)).toBe(true)
  const c = await cold($, 'fleet-check', 'w7 w9', { kind: 'composer' })
  expect(c.text.includes('! bash ~/p/apply.sh --check')).toBe(true)
  expect(c.text.includes('w9 is not a patch\'s apply line')).toBe(true)
  expect(runners(w).length).toBe(0)
  await later(40)
  expect(w.prompts.length).toBe(1)
})

test('the first input of a fresh load (how a start-up prompt arrives) does not run; sent again, it does', async ($, on) => {
  const w = world(on, { runOut: RAN, queue: Q })
  await $.session.start({ cwd: HOME + '/fleet' } as any)
  w.now += 5000
  const first = await cold($, 'fleet-run', 'w101', { kind: 'composer' })
  expect(first.text.includes('did NOT run')).toBe(true)
  expect(first.text.includes('Send it again')).toBe(true)
  expect(runners(w).length).toBe(0)
  const again = await cold($, 'fleet-run', 'w101', { kind: 'composer' })
  expect(again.text).toBe(RAN.output)
  expect(runLogs(w, 'refused: first input 5 s after the mod loaded')).toBe(1)
})
test('fresh load: the list and show are held back too; past FRESH_MS the first input is answered', async ($, on) => {
  const w = world(on, { queue: Q })
  await $.session.start({ cwd: HOME + '/fleet' } as any)
  expect((await cold($, 'fleet-show', 'w9', { kind: 'bridge' })).text.includes('did NOT run')).toBe(true)
  expect(waits(w).length).toBe(0)
})
test('fresh load: past FRESH_MS the first input is answered', async ($, on) => {
  const w = world(on, { queue: Q })
  await $.session.start({ cwd: HOME + '/fleet' } as any)
  w.now += FRESH_MS + 1
  expect((await cold($, 'fleet-run', '', { kind: 'composer' })).text.startsWith('Yours to run: 2')).toBe(true)
})
test('fresh load: with no clock to read the first input is held back all the same', async ($, on) => {
  const w = world(on, { queue: Q, noClock: true })
  expect((await cold($, 'fleet-run', '', { kind: 'composer' })).text.includes('did NOT run')).toBe(true)
  expect(waits(w).length).toBe(0)
})
test('fresh load: a peer\'s message or a refused attempt from another stamp does not lift the guard; the person\'s own does', async ($, on) => {
  const w = world(on, { queue: Q })
  await $.prompt.submit({ text: 'hi', origin: { kind: 'peer' } } as any)
  await cold($, 'fleet-run', '', { kind: 'sdk' })
  expect((await cold($, 'fleet-run', '', { kind: 'composer' })).text.includes('did NOT run')).toBe(true)
  expect(waits(w).length).toBe(0)
  expect((await cold($, 'fleet-run', '', { kind: 'composer' })).text.startsWith('Yours to run: 2')).toBe(true)
})

test('/fleet-run bare: what is waiting with a command, newest first, for the person alone; the runner is never asked', async ($, on) => {
  const w = world(on, { queue: Q })
  const r = await warm($, 'fleet-run', '')
  expect(r.isTextDisplayOnly).toBe(true)
  expect(r.context).toBe(undefined)
  const lines = r.text.split('\n')
  expect(lines[0]).toBe('Yours to run: 2 (1 more wait on an answer in words: `fleet waiting`)')
  expect(lines[1].startsWith('w9  alpha  12-16  Newer item')).toBe(true)
  expect(lines[2]).toBe('  $ bash ~/q.sh')
  expect(lines[3].startsWith('w7  beta  12-11  Older patch')).toBe(true)
  expect(lines[3].length < 160).toBe(true)
  expect(lines[4]).toBe('  $ bash ~/p/apply.sh')
  expect(lines[5]).toBe('One in full: /fleet-show w9   Run: /fleet-run w9   Several: ids on one line')
  expect(waits(w)[0].argv).toEqual(['python3', '-I', ROOT + '/lib/waiting.py', '--json', '--all'])
  expect(runners(w).length).toBe(0)
  expect((await cold($, 'fleet-show', 'list', { kind: 'bridge' })).text).toBe(r.text)
})
test('nothing to run says so, with and without questions waiting', () => {
  expect(listing({ decisions: [] })).toBe('Nothing with a command is waiting on you.')
  expect(listing({ decisions: [Q.decisions[0]] })).toBe('Nothing with a command is waiting on you (1 wait on an answer in words: `fleet waiting`).')
})
test('/fleet-show: items in full with the exact command; a patch line gets the dry-run hint; it never asks the runner', async ($, on) => {
  const w = world(on, { queue: Q })
  const r = await warm($, 'fleet-show', 'w7 w5 w3 w404')
  expect(r.isTextDisplayOnly).toBe(true)
  const parts = r.text.split('\n\n')
  expect(parts.length).toBe(4)
  expect(parts[0].startsWith('w7  open  from beta  queued 12-11\nOlder patch ' + 'x'.repeat(300) + '\n$ bash ~/p/apply.sh\nRun: /fleet-run w7   Dry run first: /fleet-check w7')).toBe(true)
  expect(parts[1].includes('(no command: it is a question, answer it in words)')).toBe(true)
  expect(parts[2].includes('w3  done')).toBe(true)
  expect(parts[2].includes('Run:')).toBe(false)
  expect(parts[3]).toBe('w404 is not in the queue')
  expect(runners(w).length).toBe(0)
  expect(shown(Q, ['w9']).includes('Dry run first')).toBe(false)
})
test('anything that is not a queue id gets the usage; nothing is read or run, whatever it says', async ($, on) => {
  const w = world(on, { queue: Q, runOut: RAN })
  await $.prompt.submit({ text: 'hello', origin: { kind: 'composer' } } as any)
  for (const [command, args] of [['fleet-run', 'date'], ['fleet-run', 'rm -rf ~'], ['fleet-run', 'w9 --check'], ['fleet-run', 'show w9'], ['fleet-show', 'w9;date'],
    ['fleet-check', ''], ['fleet-check', 'W9'], ['fleet-revert', 'w9 x'], ['fleet-run', 'help'], ['fleet-show', '--help']] as const) {
    const r = await cold($, command, args, { kind: 'composer' })
    expect(r.text).toBe(RUN_USAGE)
    expect(r.isTextDisplayOnly).toBe(true)
  }
  expect(w.runs.length).toBe(0)
})
test('a pasted second line is refused; nothing is read or run', async ($, on) => {
  const w = world(on, { queue: Q, runOut: RAN })
  const r = await warm($, 'fleet-run', 'w9\nw7')
  expect(r.text.includes('one line only')).toBe(true)
  expect(w.runs.length).toBe(0)
})
test('a queue that cannot be read is said, and the runner is not asked', async ($, on) => {
  const w = world(on, { queueExit: 1 })
  const r = await warm($, 'fleet-run', '')
  expect(r.text.includes('could not read the queue (fleet waiting --json exit 1)')).toBe(true)
  expect(runners(w).length).toBe(0)
})

test('a `!` line from the Claude app: the model is told it did not run and what to type; nothing is run', async ($, on) => {
  const w = world(on, { config: { owner: 'Sam' } })
  const p: any = await $.prompt.submit({ text: '! w12 w15', origin: { kind: 'bridge' } } as any)
  expect(p.text).toBe('! w12 w15')
  expect(p.context.length).toBe(1)
  expect(p.context[0]).toBe(bangGone('Sam') + 'What to type instead, in the app or at the terminal: `/fleet-run w12 w15`.' + BANG_END)
  expect(w.runs.length).toBe(0)
  expect(w.logs.filter((l: string) => l.split('\t')[2] === 'app-bang').length).toBe(1)
  expect(w.logs.some((l: string) => l.includes('w12'))).toBe(false)       // none of the message's words in the log
})
test('a `!` line: the hint names a command only when every line is a line of queue ids; a mode after an id gets its own', () => {
  expect(bangHint('! w12 --check')).toBe('What to type instead, in the app or at the terminal: `/fleet-check w12`.')
  expect(bangHint('! w12 \u2014revert\n! w13')).toBe('What to type instead, in the app or at the terminal: `/fleet-run w13` and `/fleet-revert w12`.')
  for (const t of ['! ls -la', '! w12\nplease', '! w12 date', '! ']) expect(bangHint(t).startsWith('It is not a line of queue ids')).toBe(true)
})
test('a `!` line gets no note from the terminal, a peer or unstamped; nor without the prefix', async ($, on) => {
  const w = world(on)
  for (const origin of [{ kind: 'composer' }, { kind: 'peer' }, { kind: 'task-notification' }, undefined]) {
    const p: any = await $.prompt.submit({ text: '! w12', ...(origin ? { origin } : {}) } as any)
    expect(p.context).toEqual([])
  }
  expect(((await $.prompt.submit({ text: 'w12 !', origin: { kind: 'bridge' } } as any)) as any).context).toEqual([])
  expect(w.runs.length).toBe(0)
})
test('with the queue feature off a `!` line from the app gets no note', async ($, on) => {
  world(on, { features: 'compaction\n' })
  expect(((await $.prompt.submit({ text: '! w12', origin: { kind: 'bridge' } } as any)) as any).context).toEqual([])
})

test('/w: with a page in config.json, its one line, for the person alone; without one it passes through', async ($, on) => {
  const w = world(on, { config: { page_url: 'https://example.com/page', page_title: 'My queue' } })
  const r: any = await cold($, PAGE.command, '', { kind: 'bridge' })
  expect(r.text).toBe('My queue: https://example.com/page')
  expect(r.isTextDisplayOnly).toBe(true)
  expect(r.context).toBe(undefined)
  expect(w.runs.length).toBe(0)
})
test('/w without a page, or with one that is not an https link, passes through', async ($, on) => {
  world(on, { config: { page_url: 'javascript:alert(1)' } })
  expect((await cold($, PAGE.command, '')).text).toBe('from core')
  expect((await cold($, 'status', '')).text).toBe('from core')
})

test('every log line goes to the kit\'s mod.log and carries the release in column 5', async ($, on) => {
  const w = world(on, { queue: Q })
  await warm($, 'fleet-run', '')
  expect(w.logs.length > 0).toBe(true)
  for (const l of w.logs) expect(l.split('\t')[4]).toBe(VERSION)
  for (const f of w.logFiles) expect(f).toBe(ROOT + '/log/mod.log')
})
test('what a command answers when its own hook fails: /fleet-show can say nothing ran, the three that run cannot', () => {
  expect(broke('show').includes('Nothing ran')).toBe(true)
  for (const v of ['run', 'check', 'revert'] as const) {
    expect(broke(v).includes('may or may not have run')).toBe(true)
    expect(broke(v).includes('/fleet-' + v)).toBe(true)
  }
})
test('by hand: a closed item and a question are said, and a dry run is offered only for a patch line', () => {
  expect(byHand(Q, ['w3'])).toContain('w3 is closed')
  expect(byHand(Q, ['w7'], 'revert')).toContain('! bash ~/p/apply.sh --revert')
  expect(byHand(Q, ['w5'], 'check')).toContain('w5 is not a patch\'s apply line')
})
test('the usage names the four commands and no flag', () => {
  for (const v of VERBS) expect(RUN_USAGE.includes('/' + v.command)).toBe(true)
  expect(RUN_USAGE.includes('--')).toBe(false)
})
