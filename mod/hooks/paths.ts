// Where the kit lives and what is switched on. Shared by register.ts and compaction.ts.
//
// The kit's folder is $HOME/.claude/fleet-kit. A mod has no home directory of its own to read, so the shell is
// asked once per load and the answer is kept in `k`, an object register() makes afresh at every load.
//
//   <root>/features           one feature name a line: queue, runner, compaction (`fleet feature on|off <name>`)
//   <root>/state/mod-mode     `off` switches the whole mod off; anything else, or no file, is on (`fleet mod off|on`)
//   <root>/config.json        { "owner": "<your name>", "page_url": "https://...", "page_title": "..." }, all optional
//   <root>/log/mod.log        one line an event: UTC time, session (8 chars), kind, text, release
//
// Every read is made when it is needed and nothing but the root is kept, so a switch takes effect at the next event.

export type Kit = { root?: string; toasted: Set<string> }
export const newKit = (): Kit => ({ toasted: new Set<string>() })

export const KIT_DIR = '.claude/fleet-kit'
export const HOME_SH = 'printf %s "$HOME"'

export async function root($: any, k: Kit): Promise<string> {
  if (k.root) return k.root
  const r = await $.process.run(['/bin/sh', '-c', HOME_SH], { timeoutMs: 5000 })
  const h = String(r?.stdout ?? '').trim().replace(/\/+$/, '')
  if (!/^\/[^\n\r]+$/.test(h)) throw new Error('fleet-kit: could not read $HOME')
  k.root = h + '/' + KIT_DIR
  return k.root
}

async function readText($: any, path: string): Promise<string> {
  try {
    if (!(await $.fs.exists(path))) return ''
    return String(await $.fs.read(path))
  } catch {
    return ''
  }
}

// The whole mod's switch. A root that cannot be found reads as off: nothing the mod does works without it.
export async function isOff($: any, k: Kit): Promise<boolean> {
  try {
    return (await readText($, (await root($, k)) + '/state/mod-mode')).trim() === 'off'
  } catch {
    return true
  }
}

export const FEATURES = ['queue', 'runner', 'compaction'] as const
export type Feature = (typeof FEATURES)[number]

export async function features($: any, k: Kit): Promise<Set<string>> {
  try {
    const t = await readText($, (await root($, k)) + '/features')
    return new Set(t.split('\n').map(l => l.trim()).filter(l => (FEATURES as readonly string[]).includes(l)))
  } catch {
    return new Set<string>()
  }
}

export type Config = { owner: string; pageUrl: string; pageTitle: string }
// The owner's name as the mod's own sentences use it; "the owner" when the file gives none.
export async function config($: any, k: Kit): Promise<Config> {
  const c: Config = { owner: 'the owner', pageUrl: '', pageTitle: 'Waiting on me' }
  try {
    const d = JSON.parse((await readText($, (await root($, k)) + '/config.json')) || '{}')
    if (typeof d?.owner === 'string' && /^[^\n\r\t`]{1,60}$/.test(d.owner.trim())) c.owner = d.owner.trim()
    if (typeof d?.page_url === 'string' && /^https:\/\/[^\s"'<>`]{4,300}$/.test(d.page_url.trim())) c.pageUrl = d.page_url.trim()
    if (typeof d?.page_title === 'string' && /^[^\n\r\t`]{1,60}$/.test(d.page_title.trim())) c.pageTitle = d.page_title.trim()
  } catch { /* the defaults */ }
  return c
}
export const cap = (s: string) => (s ? s.charAt(0).toUpperCase() + s.slice(1) : s)

export async function note($: any, k: Kit, version: string, kind: string, msg: string, failed = false) {
  try {
    const sid = String(await $.session.id()).slice(0, 8)
    const line = [new Date().toISOString(), sid, kind, msg.replace(/\s+/g, ' ').slice(0, 400), version].join('\t')
    await $.process.run(['/bin/sh', '-c', 'printf "%s\\n" "$1" >> "$2"', 'sh', line, (await root($, k)) + '/log/mod.log'])
    if (failed && !k.toasted.has(kind)) {
      k.toasted.add(kind)
      $.ui.toast('fleet-kit: ' + kind + ' failed — see ~/' + KIT_DIR + '/log/mod.log')
    }
  } catch {
    // logging must never take the session down
  }
}
