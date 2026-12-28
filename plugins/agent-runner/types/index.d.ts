export type AgentState = 'running' | 'scheduled' | 'done' | 'blocked' | 'stopped'

export type AgentRow = {
  name: string
  state: AgentState
  runs: number
  maxRuns: number
  spend: number
  budget: number
  schedule: string
  // the latest STATUS line, without "STATUS: "
  status: string
  summary: string[]
  lastStartAt: number
  lastEndAt: number
  nextRunAt: number
}

export type Snapshot = { agents: AgentRow[]; error: string; at: number }

declare module 'claude-code' {
  interface PluginState {
    'agent-runner': { snapshot: Shaped<Snapshot> }
  }
}
