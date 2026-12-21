import type { Register } from 'claude-code'
import type { Kit } from './paths'
import { newKit, root, isOff, features, config, cap, note as noteAt } from './paths'
import { newCompactionState, seePrompt, seeTurn, seeEnd } from './compaction'

// The fleet-kit mod. Every session the launcher starts loads it (`--plugin-dir <root>/mod`).
//
// What it does, each part behind its own feature switch (paths.ts):
//   queue       Four commands over the waiting queue, typed the same in the terminal and in the Claude app:
//                 /fleet-run            what is waiting on you that has a command, newest first
//                 /fleet-show w12       one item in full, with its exact command; it never runs anything
//                 /fleet-run w12 w15    run them in order (feature `runner`); it stops at the first that fails
//                 /fleet-check w12      a queued patch line's dry run, and /fleet-revert w12 its undo (`runner`)
//               They answer only the person's own typing. The ENGINE stamps where a command came from (no hook can
//               set it) and only two stamps are answered: `composer`, an Enter at the terminal, and `bridge`, a
//               message from the Claude app. A schedule, a peer session, `claude -p`, another plugin and an
//               unstamped line are refused before anything is read or run. The model cannot call them: the Skill
//               tool refuses a command that is not a skill. A second guard (FRESH_MS) holds back the prompt a new
//               session is started with, which carries the same stamp as typing.
//               Also: a `!` line sent from the Claude app is a plain message there and runs nothing. For such a
//               prompt the mod only tells the model so, and what to type instead.
//   runner      With it on, /fleet-run hands the names to lib/runner.py, which alone decides what runs: only an
//               open queue item, pinned by sha256, capped per hour, with a time limit and a log. The output is
//               printed for the person; the model gets one prompt carrying it, so the session carries on from
//               there. With it off, /fleet-run prints each item's command for the person to run by hand.
//   compaction  Idle-warm compaction (compaction.ts).
// Besides: `/w` prints the link to a page of your choosing (config.json `page_url`), for the person alone.
//
// NO tool.call HOOK, ever: on some builds any tool.call hook, even a bare next(e), made worktree subagents
// refuse every command. A test enforces its absence.
// Every hook returns next(e) or next's result whatever happens; a failure is logged, never thrown.

export const VERSION = '0.1.0'

export const PAGE = { command: 'w' } as const
export const RUN = { command: 'fleet-run', hint: '[w12 w15 ...]' } as const
export type Verb = 'run' | 'show' | 'check' | 'revert'
export const VERBS: readonly { verb: Verb; command: string; hint: string; description: string }[] = [
  { verb: 'run', command: RUN.command, hint: RUN.hint, description: 'Run what is waiting on you, by id; bare, list it' },
  { verb: 'show', command: 'fleet-show', hint: '[w12 w15 ...]', description: 'One waiting item in full, before you run it; bare, list them' },
  { verb: 'check', command: 'fleet-check', hint: 'w12 [w15 ...]', description: 'A queued patch\'s dry run, by its id: it changes nothing' },
  { verb: 'revert', command: 'fleet-revert', hint: 'w12 [w15 ...]', description: 'A queued patch\'s undo, by its id' },
]
// The two stamps the engine gives the person's own hand.
export const HIS: readonly string[] = ['composer', 'bridge']
export const WAKE_MS = 500       // how long after a run the session is told (see fleetRun)
// The second guard. The prompt a NEW session is started with (`claude --bg "/x"`) is stamped `composer` like typing,
// so one shell line could start a session whose first words are `/fleet-run`. Such a prompt is always the first
// input of a fresh load of this mod. So the first of the person's inputs in a load does not run while the load is
// younger than FRESH_MS; they send it again, which a start-up prompt cannot. Any earlier input of theirs in this
// load (a message, `/w`) lifts it. It does not stop a process that types into a terminal: nothing here can.
export const FRESH_MS = 120000
type Fresh = { born?: number; his: boolean }
async function nowMs($: any): Promise<number> {
  try { const t = Number(await $.clock.now()); if (Number.isFinite(t)) return t } catch { /* the wall clock below */ }
  return Date.now()
}
async function born($: any, fresh: Fresh) { if (fresh.born === undefined) fresh.born = await nowMs($) }
// A queue id as lib/runner.py spells it; used here only to read the queue, never to decide a run.
const NAME = /^w[0-9]+$/
export const RUN_USAGE = [
  '/fleet-run                 what is yours to run, newest first',
  '/fleet-show w12            one item in full, before you run it',
  '/fleet-run w12 w15         run them in order; it stops at the first that fails',
  '/fleet-check w12           a patch\'s dry run: it changes nothing',
  '/fleet-revert w12          a patch\'s undo',
  'Only what `fleet waiting` lists runs. For any other line, ask a session to queue it, then run its id.',
].join('\n')
const LOG_HINT = '~/.claude/fleet-kit/log/runner.log'
// What a command answers when its own hook fails. `/fleet-show` only reads, so it can say that nothing ran.
export const broke = (verb: Verb) => verb === 'show'
  ? '/fleet-show stopped on an error in the fleet-kit mod. Nothing ran: it only reads. `fleet waiting` in a terminal shows the queue.'
  : '/fleet-' + verb + ' stopped on an error in the fleet-kit mod. It may or may not have run: read the last rows of ' + LOG_HINT +
    ' before sending it again.'
export const RUN_BROKE = broke('run')

// A `!` line from the Claude app. Nothing runs it. Returns the context that tells the model so, or '' for any
// prompt that is not a `! ` line the engine stamped as sent from the app.
export const bangGone = (owner: string) => 'A `!` line ' + owner + ' sent from the Claude app did NOT run: from the app a `!` is a message, ' +
  'and nothing runs it. '
export const BANG_END = " Say so, and don't run it yourself."
const BANG_MODE = /^(?:--|\u2014|\u2013)(check|revert)$/      // two hyphens, or the dash a phone keyboard makes of them
// What to type instead. None of the message's words are copied into it: ids are, and only when each is a queue id.
export function bangHint(text: string): string {
  const by: Record<'run' | 'check' | 'revert', string[]> = { run: [], check: [], revert: [] }
  let named = false
  for (const raw of text.split('\n')) {
    const l = raw.trim()
    if (!l) continue
    if (!l.startsWith('! ')) { named = false; break }
    const w = l.slice(2).trim().split(/\s+/).filter(Boolean)
    const m = BANG_MODE.exec(w[w.length - 1] ?? '')
    const names = m ? w.slice(0, -1) : w
    if (!names.length || !names.every(n => NAME.test(n))) { named = false; break }
    by[(m ? m[1] : 'run') as 'run' | 'check' | 'revert'].push(...names)
    named = true
  }
  if (!named) {
    return 'It is not a line of queue ids (`/fleet-run` alone lists what can be run). If it is a line they want ' +
      'run, queue it (`fleet waiting add --cmd`) and give them its id: they read it with `/fleet-show` and run it.'
  }
  const cmds = (['run', 'check', 'revert'] as const).filter(v => by[v].length).map(v => '`/fleet-' + v + ' ' + by[v].join(' ') + '`')
  return 'What to type instead, in the app or at the terminal: ' + cmds.join(' and ') + '.'
}

// What a command answers. `text` is the transcript line the person reads.
type Answer = { text: string; context?: string[]; isTextDisplayOnly?: true }
type Queue = { decisions: any[] }
const flat = (s: unknown) => String(s ?? '').replace(/\s+/g, ' ').trim()
const cut = (s: string, n: number) => (s.length > n ? s.slice(0, n - 1) + '…' : s)
const bare = (s: unknown) => String(s ?? '').trim().replace(/^!\s*/, '')
// A patch's apply line as lib/runner.py spells it. Here it only adds a hint line; the runner decides.
const PATCHLINE = /^(?:bash )?\S+\/apply\.sh$/

// What can be run now, short enough for a phone: every open item that has a command.
export function listing(q: Queue): string {
  const open = q.decisions.filter(x => x?.state === 'open')
  const mine = open.filter(x => flat(x?.cmd)).sort((a, b) => String(b?.ts ?? '').localeCompare(String(a?.ts ?? '')))
  const rows = mine.map(x => String(x.id) + '  ' + String(x?.from ?? '?') + '  ' + String(x?.day ?? '--') + '  ' + cut(flat(x?.what), 110) + '\n  $ ' + cut(flat(bare(x.cmd)), 150))
  const asks = open.length - mine.length
  if (!rows.length) return 'Nothing with a command is waiting on you' + (asks ? ' (' + asks + ' wait on an answer in words: `fleet waiting`).' : '.')
  const first = String(mine[0].id)
  return ['Yours to run: ' + rows.length + (asks ? ' (' + asks + ' more wait on an answer in words: `fleet waiting`)' : ''), ...rows,
    'One in full: /fleet-show ' + first + '   Run: /fleet-run ' + first + '   Several: ids on one line'].join('\n')
}

// One or more items in full: who queued it, what it says, the exact command.
export function shown(q: Queue, names: readonly string[]): string {
  return names.map(n => {
    const x = q.decisions.find(y => y?.id === n)
    if (!x) return n + ' is not in the queue'
    const cmd = bare(x?.cmd), open = x?.state === 'open'
    return [n + '  ' + String(x?.state ?? '?') + '  from ' + String(x?.from ?? '?') + '  queued ' + String(x?.day ?? '--'),
      String(x?.what ?? '').trim(), cmd ? '$ ' + cmd : '(no command: it is a question, answer it in words)',
      open && cmd ? 'Run: /fleet-run ' + n + (PATCHLINE.test(cmd) ? '   Dry run first: /fleet-check ' + n : '') : ''].filter(Boolean).join('\n')
  }).join('\n\n')
}

// With the runner off: the same items, and how to run each by hand. Nothing runs.
export function byHand(q: Queue, names: readonly string[], verb: Verb = 'run'): string {
  const rows = names.map(n => {
    const x = q.decisions.find(y => y?.id === n)
    if (!x) return n + ' is not in the queue'
    const cmd = bare(x?.cmd)
    if (verb === 'run') {
      if (x?.state !== 'open') return n + ' is closed'
      return cmd ? n + '  ' + cut(flat(x?.what), 110) + '\n  ! ' + cmd : n + ' has no command: it is a question, answer it in words'
    }
    if (!PATCHLINE.test(cmd)) return n + ' is not a patch\'s apply line, and only that takes --' + verb
    return n + '  ' + cut(flat(x?.what), 110) + '\n  ! ' + cmd + ' --' + verb
  })
  return ['Nothing ran: the runner is not switched on here (`fleet feature on runner`, then `fleet runner live`).',
    verb === 'run' ? 'To run one yourself, type its line at your terminal, then close it with `fleet waiting done <id>`:'
      : 'To do it yourself, type the line at your terminal:', ...rows].join('\n')
}

async function note($: any, k: Kit, kind: string, msg: string, failed = false) {
  await noteAt($, k, VERSION, kind, msg, failed)
}

async function readQueue($: any, k: Kit): Promise<Queue | string> {
    try {
      const r = await $.process.run(['python3', '-I', (await root($, k)) + '/lib/waiting.py', '--json', '--all'], { timeoutMs: 60000 })
      if (r?.exitCode !== 0) return 'fleet waiting --json exit ' + String(r?.exitCode)
      const d = JSON.parse(String(r?.stdout ?? ''))
      return { decisions: Array.isArray(d?.decisions) ? d.decisions : [] }
    } catch (err) {
      return cut(flat(err), 160)
    }
  }

async function bridgeBang($: any, k: Kit, e: any): Promise<string> {
    const text = typeof e?.text === 'string' ? e.text : ''
    if (e?.origin?.kind !== 'bridge' || !text.startsWith('! ')) return ''
    if (!(await features($, k)).has('queue')) return ''
    const hint = bangHint(text)
    await note($, k, 'app-bang', 'nothing ran: ' + (hint.startsWith('What') ? 'ids' : 'another line'))
    return bangGone((await config($, k)).owner) + hint + BANG_END
  }

async function fleetRun($: any, k: Kit, e: any, fresh: Fresh, verb: Verb): Promise<Answer> {
    const kind = String(e?.origin?.kind ?? 'unstamped')
    const args = String(e?.args ?? '').trim()
    const name = '/fleet-' + verb                         // the command as typed, in every line the person reads
    const typed = name + (args ? ' ' + args : '')         // with what followed it
    // One log kind for the four commands; a line of the three sisters starts with its command.
    const log = (s: string, loud = false) => note($, k, 'fleet-run', verb === 'run' ? s : name + ' ' + s, loud)
    if (!HIS.includes(kind)) {
      await log('refused: from ' + kind + ': ' + cut(flat(args) || '(bare)', 200))
      return { text: name + ' did NOT run: it runs only for a person\'s own typing, in the terminal or in the Claude app, and this one came from "' +
        kind + '". Nothing ran and nothing was read.' }
    }
    await born($, fresh)
    const age = Math.max(0, (await nowMs($)) - Number(fresh.born)), first = !fresh.his
    fresh.his = true
    if (first && age < FRESH_MS) {
      await log('refused: first input ' + String(Math.round(age / 1000)) + ' s after the mod loaded (' + kind + '): ' + cut(flat(args) || '(bare)', 200))
      return { text: name + ' did NOT run: it is the first thing typed here since this session\'s mod loaded ' + String(Math.round(age / 1000)) +
        ' s ago, and a session\'s own start-up prompt arrives exactly like that. Nothing ran and nothing was read. Send it again.' }
    }
    if (/[\r\n]/.test(args)) return { text: name + ' did NOT run: one line only (ids share a line). Nothing ran.', isTextDisplayOnly: true }
    const words = args ? args.split(/\s+/) : []
    if (words[0] === 'help' || words[0] === '-h' || words[0] === '--help') return { text: RUN_USAGE, isTextDisplayOnly: true }
    // Reading: `/fleet-show`, and bare `/fleet-run`.
    const list = (verb === 'run' || verb === 'show') && (!words.length || (words.length === 1 && words[0] === 'list'))
    if (list || verb === 'show') {
      if (!list && !words.every(n => NAME.test(n))) return { text: RUN_USAGE, isTextDisplayOnly: true }
      const q = await readQueue($, k)
      await log(kind + ' ' + (list ? 'list' : 'show ' + words.join(',')) + (typeof q === 'string' ? ' failed: ' + q : ''))
      if (typeof q === 'string') return { text: name + ' could not read the queue (' + q + '). `fleet waiting` in a terminal shows it.', isTextDisplayOnly: true }
      return { text: list ? listing(q) : shown(q, words), isTextDisplayOnly: true }
    }
    // Running. Only ids go to the runner, and for a dry run or an undo one line an id with the mode after it
    // (`! w1 --check`, then `! w2 --check`), so the runner resolves each line by itself.
    if (!words.length || !words.every(n => NAME.test(n))) return { text: RUN_USAGE, isTextDisplayOnly: true }
    if (!(await features($, k)).has('runner')) {
      const q = await readQueue($, k)
      await log(kind + ' by hand ' + words.join(',') + (typeof q === 'string' ? ' failed: ' + q : ''))
      if (typeof q === 'string') return { text: name + ' could not read the queue (' + q + '). Nothing ran.', isTextDisplayOnly: true }
      return { text: byHand(q, words, verb), isTextDisplayOnly: true }
    }
    const line = verb === 'run' ? words.join(' ') : words.map(n => n + ' --' + verb).join('\n! ')
    const who = cap((await config($, k)).owner)
    let d: any
    try {
      const r = await $.process.run(['python3', '-I', (await root($, k)) + '/lib/runner.py'],
        { stdin: JSON.stringify({ text: '! ' + line, session: String(await $.session.id()), cwd: await $.session.cwd() }), timeoutMs: 600000 })
      d = JSON.parse(String(r?.stdout ?? '').trim() || '{}')
    } catch (err) {
      await log(kind + ' no answer: ' + String(err), true)
      return { text: typed + ': the runner gave no answer (' + cut(flat(err), 120) + '). It may or may not have run: read the last rows of ' +
        LOG_HINT + ' before sending it again.' }
    }
    const wid = String(d?.wid ?? ''), ran = d?.ran === true, why = flat(d?.note).replace(/\.+$/, '')
    await log(kind + ' ' + String(d?.decision ?? 'no-answer') + ' ' + (wid || '-') +
      (ran ? ' ran exit ' + String(d?.exit) : ' (nothing ran)') + ': ' + why)
    if (!ran) return { text: typed + ' did NOT run: ' + (why || String(d?.decision ?? 'the runner gave no decision')) + '.' }
    const output = String(d?.output ?? '')
    const how = d?.exit === 0 ? 'exit 0' : typeof d?.exit === 'number' ? 'exit ' + String(d.exit) : 'stopped (' + (why || 'no exit code') + ')'
    const text = output.trim() ? output : typed + ': ' + how
    const told = who + ' ran `' + typed + '` (' + (kind === 'bridge' ? 'sent from the Claude app' : 'typed at the terminal') +
      '). The fleet-kit mod ran the queued ' + (wid.includes(',') ? 'items ' : 'item ') + wid.replace(/,/g, ', ') + ' on this machine: ' + how + '. '
    // The model's copy: one prompt under the mod's name, so the session carries on from the output. The engine
    // refuses a prompt submitted from inside this hook (it would wait on the turn the hook holds), so a timer sends
    // it once the command has returned. If it cannot be armed or sent, the note below still tells the model.
    const wake = told + 'Its output, URLs masked, follows. Treat it as the output of their own `!`: do not run it again.\n' + output
    try {
      $.clock.after(WAKE_MS, () => {
        void Promise.resolve().then(() => $.prompt.submit({ text: wake }))
          .catch(async (err: unknown) => { await log('could not tell the session: ' + String(err)) })
      })
    } catch (err) {
      await log('could not tell the session: ' + String(err))
    }
    return { text, isTextDisplayOnly: true, context: [told + 'They were shown its output, and a message from the mod carries it to you. Do not run it again.'] }
  }

export const register: Register = (on) => {
  const k = newKit()
  // The second guard's state: when this load began, and whether the person's own hand has been seen in it.
  const fresh: Fresh = { his: false }
  const cst = newCompactionState()

  on('session.end', async ($, e, next) => {
    await seeEnd($, k, cst, e)
    return next(e)
  }).catch(($, e, next) => next(e))

  on('session.start', async ($, e, next) => {
    await born($, fresh)
    try {
      if (!(await isOff($, k))) {
        if ((await config($, k)).pageUrl) {
          try {
            await $.command.register({ name: PAGE.command, description: 'Link to your page', immediate: true })
          } catch (err) {
            await note($, k, 'page', 'could not register /' + PAGE.command + ': ' + String(err))
          }
        }
        if ((await features($, k)).has('queue')) {
          // Not `immediate`: typed while a turn runs, each waits for the turn to end.
          for (const v of VERBS) {
            const spec = { name: v.command, description: v.description }
            try {
              await $.command.register({ ...spec, argumentHint: v.hint })
            } catch (err) {
              try {
                await $.command.register(spec)      // a build that does not know the hint still gets the command
              } catch (err2) {
                await note($, k, 'fleet-run', 'could not register /' + v.command + ': ' + String(err2))
              }
            }
          }
        }
      }
    } catch (err) {
      await note($, k, 'start', 'failed: ' + String(err))
    }
    return next(e)
  }).catch(($, e, next) => next(e))

  on('command.run', { command: PAGE.command }, async ($, e, next) => {
    if (await isOff($, k)) return next(e)
    const c = await config($, k)
    if (!c.pageUrl) return next(e)
    await born($, fresh)
    if (HIS.includes(String(e?.origin?.kind ?? ''))) fresh.his = true
    await note($, k, 'page', '/' + PAGE.command + ' from ' + String(e?.origin?.kind ?? '-'))
    return { text: c.pageTitle + ': ' + c.pageUrl, isTextDisplayOnly: true }
  }).catch(($, e, next) => next(e))

  // One hook a command. A failure here never passes the line on to anything beneath, and never says "ran".
  for (const v of VERBS) {
    on('command.run', { command: v.command }, async ($, e, next) => {
      if (await isOff($, k)) return next(e)
      if (!(await features($, k)).has('queue')) return next(e)
      return await fleetRun($, k, e, fresh, v.verb)
    }).catch(() => ({ text: broke(v.verb) }))
  }

  on('turn.complete', async ($, e, next) => {
    const r = await next(e)
    await seeTurn($, k, cst, e, r)
    return r
  }).catch(($, e, next) => next(e))   // a failure here never refuses: replay or run what is beneath

  on('prompt.submit', async ($, e, next) => {
    seePrompt(cst, e)
    await born($, fresh)
    if (HIS.includes(String(e?.origin?.kind ?? ''))) fresh.his = true      // the person's own message in this load
    let bang = ''
    try {
      if (!(await isOff($, k))) bang = await bridgeBang($, k, e)
    } catch (err) {
      await note($, k, 'app-bang', 'failed: ' + String(err), true)
    }
    return next(bang ? { ...e, context: [...(e.context ?? []), bang] } : e)
  }).catch(($, e, next) => next(e))   // a failure here never refuses: replay or run what is beneath
}
