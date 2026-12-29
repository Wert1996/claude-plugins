import { atom, read, update } from 'claude-code'
import type { EngineInterface, Register } from 'claude-code'

import type { AgentRow, AgentState, Snapshot } from '../types'

type Dollar = EngineInterface

const PANE = 'agents'
const POLL_MS = 5000
const EMPTY: Snapshot = { agents: [], error: '', at: 0 }
// bump when AgentRow changes: an older stored value is then ignored
const snapshot = atom({ plugin: 'agent-runner', key: 'snapshot' } as const, EMPTY, {
  shape: 'snapshot-2',
})

// summaries are Slack Markdown; the pane shows plain text
const plainLine = (l: string) =>
  l
    .trim()
    .replace(/^#+\s+/, '')
    .replace(/^[-*]\s+/, '• ')
    .replace(/\*\*/g, '')
    .replace(/\[([^\]]+)\]\([^)\s]+\)/g, '$1')

const COLOR: Record<AgentState, string> = {
  running: 'claude',
  scheduled: 'suggestion',
  blocked: 'warning',
  stopped: 'inactive',
  done: 'success',
}
const GLYPH: Record<AgentState, string> = {
  running: '●',
  scheduled: '◷',
  blocked: '▲',
  stopped: '■',
  done: '✓',
}
const LABEL: Record<AgentState, string> = {
  running: 'running',
  scheduled: 'scheduled',
  blocked: 'needs you',
  stopped: 'stopped',
  done: 'done',
}
const ORDER: AgentState[] = ['running', 'blocked', 'scheduled', 'stopped', 'done']
const isLive = (a: AgentRow) => a.state === 'running' || a.state === 'scheduled'
const isActive = (a: AgentRow) => isLive(a) || a.state === 'blocked'

// ---------- reading agent-runner's files ----------

// config.env is written with bash printf %q
const unquote = (v: string) =>
  v.length >= 2 && v.startsWith("'") && v.endsWith("'") ? v.slice(1, -1) : v.replace(/\\(.)/g, '$1')

const parseCfg = (text: string) => {
  const cfg: Record<string, string> = {}
  for (const line of text.split('\n')) {
    const i = line.indexOf('=')
    if (i > 0) cfg[line.slice(0, i)] = unquote(line.slice(i + 1))
  }
  return cfg
}

const readOr = async ($: Dollar, path: string) => {
  try {
    return await $.fs.read(path)
  } catch {
    return ''
  }
}

const has = async ($: Dollar, path: string) => {
  try {
    return await $.fs.exists(path)
  } catch {
    return false
  }
}

// this build's fs.read has no ranges; skip logs near its 4 MiB cap
const readLog = async ($: Dollar, path: string) => {
  try {
    const { size } = await $.fs.stat(path)
    return size > 2 * 1024 * 1024 ? '' : await $.fs.read(path)
  } catch {
    return ''
  }
}

const rootOf = async ($: Dollar) => {
  const home = await $.env.get('HOME')
  return home ? `${home}/.claude/agent-runner` : ''
}

const num = (t: string | undefined) => {
  const n = Number((t ?? '').trim())
  return Number.isFinite(n) ? n : 0
}

// ---------- schedule ----------

const fieldMatches = (field: string, value: number, lo: number, hi: number): boolean =>
  field.split(',').some(part => {
    if (part === '*') return true
    const step = /^\*\/(\d+)$/.exec(part)
    if (step) return Number(step[1]) > 0 && (value - lo) % Number(step[1]) === 0
    const range = /^(\d+)-(\d+)$/.exec(part)
    if (range) return value >= Number(range[1]) && value <= Number(range[2])
    return /^\d+$/.test(part) && Number(part) === value && value >= lo && value <= hi
  })

// same subset agent.sh accepts: "min hour * * dow"
const nextCron = (cron: string, from: number): number => {
  const [m, h, , , dow] = cron.trim().split(/\s+/)
  if (!m || !h || !dow) return 0
  const t = new Date(from)
  t.setSeconds(0, 0)
  for (let i = 0; i < 8 * 24 * 60; i++) {
    t.setMinutes(t.getMinutes() + 1)
    const day = t.getDay()
    const isDay = fieldMatches(dow, day, 0, 7) || (day === 0 && fieldMatches(dow, 7, 0, 7))
    if (isDay && fieldMatches(h, t.getHours(), 0, 23) && fieldMatches(m, t.getMinutes(), 0, 59)) return t.getTime()
  }
  return 0
}

const scheduleText = (cfg: Record<string, string>) => {
  if (cfg.CRON === '0 */2 * * *') return 'every 2h'
  if (cfg.CRON) return `cron ${cfg.CRON}`
  const s = num(cfg.EVERY_S)
  return s >= 3600 && s % 3600 === 0 ? `every ${s / 3600}h` : s >= 60 ? `every ${Math.round(s / 60)}m` : 'interval'
}

// ---------- loading ----------

const loadAgent = async ($: Dollar, root: string, name: string, now: number): Promise<AgentRow | undefined> => {
  const dir = `${root}/${name}`
  const cfg = parseCfg(await readOr($, `${dir}/config.env`))
  if (!cfg.NAME) return undefined

  const wt = cfg.WT ?? ''
  const [progressText, summaryText, lastSummaryText, logText, runsText, spendText] = await Promise.all([
    wt ? readOr($, `${wt}/AGENT_PROGRESS.md`) : Promise.resolve(''),
    wt ? readOr($, `${wt}/.agent/summary.md`) : Promise.resolve(''),
    wt ? readOr($, `${wt}/.agent/last-summary.md`) : Promise.resolve(''),
    readLog($, `${dir}/run.log`),
    readOr($, `${dir}/runs`),
    readOr($, `${dir}/spend`),
  ])
  const [isRunning, isDone, isScheduled] = await Promise.all([
    has($, `${dir}/lock`),
    has($, `${dir}/DONE`),
    cfg.PLIST ? has($, cfg.PLIST) : Promise.resolve(false),
  ])

  const statusLine =
    progressText
      .split('\n')
      .filter(l => l.startsWith('STATUS:'))
      .pop() ?? ''
  const status = statusLine.replace(/^STATUS:\s*/, '').trim()

  let lastStartAt = 0
  let lastEndAt = 0
  for (const line of logText.split('\n')) {
    const hit = /^(\S+) run \d+ (start|end)/.exec(line)
    if (!hit) continue
    const at = Date.parse(hit[1] ?? "")
    if (!Number.isFinite(at)) continue
    if (hit[2] === 'start') lastStartAt = at
    else lastEndAt = at
  }

  const state: AgentState = isRunning
    ? 'running'
    : isDone
      ? 'done'
      : status.startsWith('BLOCKED')
        ? 'blocked'
        : isScheduled
          ? 'scheduled'
          : 'stopped'

  const nextRunAt =
    state !== 'scheduled'
      ? 0
      : cfg.CRON
        ? nextCron(cfg.CRON, now)
        : lastStartAt
          ? lastStartAt + num(cfg.EVERY_S) * 1000
          : 0

  // the runner clears summary.md while a run works; show the previous one
  const summary = (summaryText.trim() || lastSummaryText.trim())
    .split('\n')
    .map(plainLine)
    .filter(Boolean)
    .slice(0, 8)

  return {
    name: cfg.NAME,
    state,
    runs: num(runsText),
    maxRuns: num(cfg.MAX_RUNS),
    spend: num(spendText),
    budget: num(cfg.BUDGET),
    schedule: scheduleText(cfg),
    status,
    summary,
    lastStartAt,
    lastEndAt,
    nextRunAt,
  }
}

const refresh = async ($: Dollar) => {
  try {
    const now = Date.now()
    const root = await rootOf($)
    const entries = root && (await has($, root)) ? await $.fs.list(root) : []
    const names = entries.map(e => e.name).filter(n => n !== 'bin' && !n.includes('.'))
    const loaded = await Promise.all(names.map(n => loadAgent($, root, n, now).catch(() => undefined)))
    const agents = loaded
      .filter((a): a is AgentRow => a !== undefined)
      .sort(
        (a, b) =>
          ORDER.indexOf(a.state) - ORDER.indexOf(b.state) ||
          Math.max(b.lastEndAt, b.lastStartAt) - Math.max(a.lastEndAt, a.lastStartAt),
      )
    await update($, snapshot, () => ({ agents, error: '', at: now }))
    return agents
  } catch (err) {
    // keep the last good rows; show why the refresh failed
    await update($, snapshot, s => ({ ...s, error: `refresh failed: ${String(err)}` })).catch(() => {})
    return undefined
  }
}

// stop and resume also post to Slack, which takes a few seconds
const agentCmd = async ($: Dollar, cmd: 'stop' | 'resume' | 'run-now', name: string) => {
  const root = await rootOf($)
  try {
    const { exitCode, stdout, stderr } = await $.process.run(['/bin/bash', `${root}/bin/agent.sh`, cmd, name], {
      timeoutMs: 120000,
    })
    $.ui.toast(exitCode === 0 ? stdout.split('\n')[0] || `${cmd} ${name}` : `${cmd} failed: ${stderr.trim()}`)
  } catch (err) {
    $.ui.toast(`${cmd} failed: ${String(err)}`)
  }
  await refresh($)
}

// ---------- formatting ----------

const span = (ms: number) => {
  const s = Math.max(0, Math.round(ms / 1000))
  if (s < 60) return `${s}s`
  const m = Math.round(s / 60)
  if (m < 60) return `${m}m`
  const h = Math.floor(m / 60)
  if (h < 24) return m % 60 ? `${h}h ${m % 60}m` : `${h}h`
  return `${Math.round(h / 24)}d`
}

const money = (n: number) => `$${n.toFixed(2)}`

const whenText = (a: AgentRow, now: number) => {
  if (a.state === 'running') return a.lastStartAt ? `run ${a.runs} · ${span(now - a.lastStartAt)}` : `run ${a.runs}`
  if (a.state === 'scheduled') return a.nextRunAt ? `next in ${span(a.nextRunAt - now)}` : a.schedule
  const last = Math.max(a.lastEndAt, a.lastStartAt)
  return last ? `${span(now - last)} ago` : 'never ran'
}

const budgetColor = (a: AgentRow) => {
  const f = a.budget > 0 ? a.spend / a.budget : 0
  return f >= 0.9 ? 'error' : f >= 0.7 ? 'warning' : 'success'
}

// ---------- hooks ----------

let liveSeen = new Set<string>()

// open only when an agent newly goes live, so a closed pane stays closed
const openOnNewLive = (agents: AgentRow[] | undefined, $: Dollar) => {
  if (!agents) return
  const live = new Set(agents.filter(isLive).map(a => a.name))
  const isNew = [...live].some(n => !liveSeen.has(n))
  liveSeen = live
  if (isNew) void $.ui.open({ id: PANE, title: 'Agents' }).catch(() => {})
}

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    const started = await next(e)
    await $.command.register({ name: 'agents-pane', description: 'Show agent-runner agents in a pane' }).catch(() => {})
    openOnNewLive(await refresh($), $)
    $.clock.every(POLL_MS, () => {
      void refresh($).then(agents => openOnNewLive(agents, $))
    })
    return started
  })

  on('command.run', { command: 'agents-pane' }, async $ => {
    await refresh($)
    await $.ui.open({ id: PANE, title: 'Agents' })
    return { text: 'Agents pane opened.' }
  }).catch(() => ({ text: 'Could not open the agents pane.' }))

  on('ui.render', { component: 'Pane', requestId: PANE }, async ($, e) => {
    const { Box, Text, Button, Progress } = $.ui.resolve(e)
    const snap = await read($, snapshot)
    const now = snap.at || Date.now()
    const active = snap.agents.filter(isActive)
    const finished = snap.agents.filter(a => !isActive(a))
    const total = snap.agents.reduce((sum, a) => sum + a.spend, 0)
    const liveCount = snap.agents.filter(isLive).length

    // the desktop's minimized widget: one line per agent
    if (e.props.placement === 'widget') {
      return (
        <Box flexDirection="column">
          {active.length === 0 && <Text dimColor>No live agents</Text>}
          {active.map(a => (
            <Text>
              <Text color={COLOR[a.state]}>{GLYPH[a.state]}</Text> {a.name} <Text dimColor>{whenText(a, now)}</Text>
            </Text>
          ))}
        </Box>
      )
    }

    const card = (a: AgentRow) => (
      <Box
        key={`card-${a.name}`}
        flexDirection="column"
        borderStyle="round"
        borderColor={COLOR[a.state]}
        borderDimColor={a.state === 'scheduled'}
        paddingX={1}
        gap={0}
      >
        <Box flexDirection="row" justifyContent="space-between">
          <Text>
            <Text color={COLOR[a.state]}>{GLYPH[a.state]}</Text> <Text weight="bold">{a.name}</Text>{' '}
            <Text color={COLOR[a.state]}>{LABEL[a.state]}</Text>
          </Text>
          <Text dimColor tabular>
            {whenText(a, now)}
          </Text>
        </Box>

        {a.state === 'blocked' && (
          <Text color="warning">
            {a.status.replace(/^BLOCKED:\s*/, '')}
          </Text>
        )}

        {a.summary.map(line => {
          const isNeeds = /^(• )?needs you/i.test(line)
          const isNext = /^(• )?next/i.test(line)
          return (
            <Text color={isNeeds ? 'warning' : undefined} dimColor={isNext} weight={isNeeds ? 'semibold' : undefined}>
              {line}
            </Text>
          )
        })}
        {a.summary.length === 0 && a.state !== 'blocked' && (
          <Text dimColor>{a.state === 'running' ? 'First run in progress…' : 'No summary yet.'}</Text>
        )}

        <Progress
          label={`Budget · run ${a.runs}/${a.maxRuns} · ${a.schedule}`}
          value={a.spend}
          max={a.budget}
          valueText={`${money(a.spend)} of ${money(a.budget)}`}
          color={budgetColor(a)}
        />

        <Box flexDirection="row" gap={1}>
          {a.state === 'scheduled' && (
            <Button key={`run-${a.name}`} label="Run now" variant="primary" onPress={() => agentCmd($, 'run-now', a.name)} />
          )}
          {isLive(a) && (
            <Button key={`stop-${a.name}`} label="Stop" variant="secondary" onPress={() => agentCmd($, 'stop', a.name)} />
          )}
          {a.state === 'blocked' && (
            <Button key={`resume-${a.name}`} label="Resume" variant="primary" onPress={() => agentCmd($, 'resume', a.name)} />
          )}
        </Box>
      </Box>
    )

    const row = (a: AgentRow) => (
      <Box key={`row-${a.name}`} flexDirection="row" justifyContent="space-between" alignItems="center">
        <Text wrap="truncate">
          <Text color={COLOR[a.state]}>{GLYPH[a.state]}</Text> {a.name}{' '}
          <Text dimColor>
            {LABEL[a.state]} {whenText(a, now)} · {money(a.spend)}
          </Text>
        </Text>
        <Button key={`resume-${a.name}`} label="Resume" plain onPress={() => agentCmd($, 'resume', a.name)} />
      </Box>
    )

    return (
      <Box flexDirection="column" gap={1}>
        <Box flexDirection="row" justifyContent="space-between">
          <Text weight="bold">
            {liveCount} live
            <Text dimColor>
              {' '}
              · {snap.agents.length} total · {money(total)} spent
            </Text>
          </Text>
        </Box>

        {snap.error !== '' && <Text color="error">{snap.error}</Text>}

        {snap.agents.length === 0 && (
          <Box flexDirection="column">
            <Text>No agents yet.</Text>
            <Text dimColor>Start one: /agent-runner:start "your goal"</Text>
            <Text dimColor>Runs every 2h, reports to Slack if set up, stops itself when done.</Text>
          </Box>
        )}

        {active.map(card)}

        {finished.length > 0 && (
          <Box flexDirection="column">
            <Text dimColor weight="semibold">
              Finished
            </Text>
            {finished.map(row)}
          </Box>
        )}
      </Box>
    )
  })
}
