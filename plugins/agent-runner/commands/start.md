---
description: Start a scheduled local agent on any goal (default every 2h, optional Slack thread)
argument-hint: "<goal>" [--cron "0 */2 * * *"] [--budget 20] [--max-runs 100] [--repo <path>] [--dir <a,b>] [--done-cmd "<cmd>"] [--preflight "<cmd>"] [--allow "<tools>"] [--no-slack] [--name <n>]
---

Run this with the Bash tool, passing the arguments through unchanged:

`bash "${CLAUDE_PLUGIN_ROOT}/scripts/agent.sh" start $ARGUMENTS`

If `CLAUDE_PLUGIN_ROOT` is empty, find it with `ls ~/.claude/plugins/cache/*/agent-runner/*/scripts/agent.sh | tail -1`.

Notes for you, not to repeat unless relevant:
- Without `--repo` the agent works in its own folder `~/agent-workspaces/<name>`. If the user says "in this repo", add `--repo "$PWD"` (a git worktree on branch `agent/<name>`).
- `--dir` gives read/write access to extra folders, comma-separated.
- The agent judges itself done or blocked; `--done-cmd` adds a hard check on top.

Report the script's output, nothing else.
