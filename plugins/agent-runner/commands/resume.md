---
description: Resume a stopped, blocked or done agent (optionally with a new budget, cap or schedule)
argument-hint: "<name>" [--budget N] [--max-runs N] [--cron "<expr>"]
---

Run with the Bash tool: `bash "${CLAUDE_PLUGIN_ROOT}/scripts/agent.sh" resume $ARGUMENTS`

If `CLAUDE_PLUGIN_ROOT` is empty, use `~/.claude/agent-runner/bin/agent.sh` instead.
If it says the budget cap was hit before, suggest `--budget` in one line. Report the output as is.
