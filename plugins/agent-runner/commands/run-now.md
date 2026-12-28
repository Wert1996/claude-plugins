---
description: Trigger a scheduled agent's next run immediately
argument-hint: "<name>"
---

Run with the Bash tool: `bash "${CLAUDE_PLUGIN_ROOT}/scripts/agent.sh" run-now $ARGUMENTS`

If `CLAUDE_PLUGIN_ROOT` is empty, use `~/.claude/agent-runner/bin/agent.sh` instead.
Report the output as is.
