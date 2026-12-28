---
description: Show scheduled local agents - state, runs, spend, last commit
argument-hint: "[name]"
---

Run with the Bash tool: `bash "${CLAUDE_PLUGIN_ROOT}/scripts/agent.sh" status $ARGUMENTS`

If `CLAUDE_PLUGIN_ROOT` is empty, use `~/.claude/agent-runner/bin/agent.sh` instead.
Report the output as is. If asked for detail on one agent, also show the last 20 lines of `~/.claude/agent-runner/<name>/run.log` and `AGENT_PROGRESS.md` in its workspace (the path status prints).
