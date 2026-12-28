import { expect, test } from 'claude-code/testing'

const PANE = {
  plugin: 'agent-runner',
  component: 'Pane',
  requestId: 'agents',
  props: {
    title: 'Agents',
    isFocused: false,
    bodyColumns: 80,
    placement: 'dock',
    scroll: { offset: 0, bodyRows: 30 },
    view: {},
  },
} as const

const NOW = Date.parse('2026-12-28T10:00:00Z')
const ROW = {
  name: 'docs-refresh',
  state: 'scheduled',
  runs: 2,
  maxRuns: 100,
  spend: 0.42,
  budget: 1.5,
  schedule: 'every 2h',
  status: 'CONTINUE',
  summary: ['done: rewrote 4 guides, all links pass', 'next: add examples', 'needs you: pick a docs theme'],
  lastStartAt: NOW - 30 * 60000,
  lastEndAt: NOW - 25 * 60000,
  nextRunAt: NOW + 90 * 60000,
}

const seed = (on: any, agents: object[]) =>
  on('state.get', () => ({
    value: { value: { shape: 'snapshot-2', value: { agents, error: '', at: NOW } }, version: 1 },
  }))

const allText = async (ui: any) =>
  ((await ui.findAll({})) as { type: string; text?: string }[])
    .filter(n => n.type === 'Text' || n.type === 'Progress')
    .map(n => n.text ?? '')
    .join(' | ')

test('a scheduled agent is a card with summary, next run, budget and buttons, on every surface', async ($, on) => {
  seed(on, [ROW])
  for (const surface of ['terminal', 'desktop', 'vscode', 'mobile'] as const) {
    const ui = await $.ui.mount({ ...PANE, surface })
    const text = await allText(ui)
    expect(text).toContain('docs-refresh')
    expect(text).toContain('next in 1h 30m')
    expect(text).toContain('needs you: pick a docs theme')
    expect(text).toContain('$0.42 of $1.50')
    expect(await ui.find({ type: 'Button', key: 'run-docs-refresh' })).toBeDefined()
    expect(await ui.find({ type: 'Button', key: 'stop-docs-refresh' })).toBeDefined()
    await ui.unmount()
  }
})

test('done and stopped agents collapse into Finished rows with Resume', async ($, on) => {
  seed(on, [
    { ...ROW, name: 'old-one', state: 'done', status: 'DONE: shipped', nextRunAt: 0 },
    { ...ROW, name: 'paused', state: 'stopped', nextRunAt: 0 },
  ])
  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  const text = await allText(ui)
  expect(text).toContain('Finished')
  expect(text).toContain('0 live')
  expect(await ui.find({ type: 'Button', key: 'resume-old-one' })).toBeDefined()
  expect(await ui.find({ type: 'Button', key: 'resume-paused' })).toBeDefined()
  expect(text).not.toContain(' of $1.50')
  await ui.unmount()
})

test('a blocked agent shows what it needs and a Resume button', async ($, on) => {
  seed(on, [{ ...ROW, state: 'blocked', status: 'BLOCKED: need an API key', nextRunAt: 0 }])
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await allText(ui)).toContain('need an API key')
  expect(await ui.find({ type: 'Button', key: 'resume-docs-refresh' })).toBeDefined()
  expect(await ui.find({ type: 'Button', key: 'stop-docs-refresh' })).toBeUndefined()
  await ui.unmount()
})

test('no agents shows how to start one', async ($, on) => {
  seed(on, [])
  const ui = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect(await allText(ui)).toContain('/agent-runner:start')
  await ui.unmount()
})

test('the desktop widget is one line per live agent', async ($, on) => {
  seed(on, [ROW])
  const ui = await $.ui.mount({ ...PANE, props: { ...PANE.props, placement: 'widget' }, surface: 'desktop' })
  expect(await allText(ui)).toContain('docs-refresh')
  expect(await ui.find({ type: 'Button' })).toBeUndefined()
  await ui.unmount()
})
