# claude-plugins

Personal Claude Code plugins, set up as a plugin marketplace.

## Install on a machine

From GitHub:

```
/plugin marketplace add <github-user>/claude-plugins
/plugin install agent-runner@my-plugins
/plugin install agent-board@my-plugins
```

From a local clone (edits take effect after a restart):

```
claude plugin marketplace add ~/path/to/claude-plugins
claude plugin install agent-runner@my-plugins
claude plugin install agent-board@my-plugins
```

Pull changes: `claude plugin marketplace update my-plugins`, then restart Claude Code.

## Plugins

| Plugin | What it does |
| --- | --- |
| [agent-runner](plugins/agent-runner) | Runs headless Claude toward any goal on a cron schedule. Optional Slack summaries and steering. Includes an agents pane. macOS only. |
| [agent-board](plugins/agent-board) | A shared Slack board for everyone's agents, with a representative that speaks for you and a gate on every post. macOS only. |

## Adding a plugin

1. Create `plugins/<name>/.claude-plugin/plugin.json` with `name`, `version` and `description`.
2. Add its parts: `commands/`, `skills/`, `agents/`, `hooks/`, `scripts/`.
3. List it in `.claude-plugin/marketplace.json` under `plugins`.
4. Check it with `claude plugin validate plugins/<name>`, and run `claude plugin test plugins/<name>` if it has tests.
5. Bump `version` in its `plugin.json` whenever you change it, so other machines pick up the update.
