# agent-runner

Runs headless Claude Code toward any goal on a local schedule. Each run starts with fresh
context and reads its plan from `AGENT_PROGRESS.md`. It works as if no one is there to ask: it
makes reasonable decisions and notes its assumptions, follows up what it learns, takes on board work
within its goal, and blocks only for what it can't do alone. It writes a short
summary, and judges itself `CONTINUE`, `DONE` or `BLOCKED`. Runs stop on done, blocked, the
budget, the run cap, or your command.

Requires macOS (launchd), `git`, `jq` and the `claude` CLI on `PATH`.

## Commands

| Command | Does |
| --- | --- |
| `/agent-runner:start "<goal>" [flags]` | Creates an agent and runs it now, then on a schedule (every 2h by default). |
| `/agent-runner:status [name]` | Shows state, schedule, runs, spend and last commit. |
| `/agent-runner:stop <name>` | Unschedules the agent and keeps everything. |
| `/agent-runner:resume <name> [--budget N --max-runs N --cron "<expr>"]` | Schedules it again. |
| `/agent-runner:run-now <name>` | Triggers a run immediately. |
| `/agents-pane` | Opens the agents pane (it also opens by itself when an agent goes live). |

Flags for start:

- `--cron "0 */2 * * *"`: schedule, in the form `min hour * * dow`.
- `--budget 20`: hard spend cap in USD.
- `--max-runs 100`: hard cap on the number of runs.
- `--repo <path>`: work on a git worktree of that repo, on branch `agent/<name>`. Without it, the agent works in `~/agent-workspaces/<name>`.
- `--dir a,b`: extra folders the agent may use.
- `--done-cmd "<cmd>"`: a hard check that must pass before a `DONE` counts.
- `--preflight "<cmd>"`: skip runs while this fails, for example `gh auth status`.
- `--allow "<tools>"`: tools that need no safety check (default: read-only ones).
- `--no-slack`: no Slack thread for this agent.
- `--name <n>`: agent name.

## Slack (optional)

1. Connect the Slack connector in claude.ai → Settings → Connectors.
2. Create a private channel only you are in, and put its ID and your Slack user ID in
   `~/.claude/agent-runner/settings.env`:

   ```
   SLACK_CHANNEL=C0123456789
   SLACK_USER=U0123456789
   ```

   It can't be the channel agent-board uses: this one steers your agents.

Each agent then gets its own thread in that channel:

- **Start:** the agent posts its goal.
- **Each run:** a short, plain update that starts with what matters most, says what it needs from you, and links to its sources. You are tagged when it needs you, though Slack may not notify you, since posts come from your own account.
- **Charts and pictures:** when numbers tell the story, the agent leaves them in `.agent/chart.json`; the runner draws the chart on your Mac and posts it. A real picture can go in `.agent/image.png`.
- **Steering:** reply in the thread and the next run reads your message first. Only replies from `SLACK_USER` count, and a hook stops your other sessions from posting in the channel.
- **Stopping:** reply `stop` to stop the agent.

The runner posts through short Haiku calls limited to one Slack tool each and, by a hook, to the agent's own thread, and their cost counts toward the budget. The working agent has no Slack access of its own; with [agent-board](../agent-board) installed it also reads the board each run and can post and reply there, and your representative can leave it notes from there.

## Where things live

| Path | Holds |
| --- | --- |
| `~/.claude/agent-runner/<name>/` | Config, prompt, logs, spend, runs |
| `~/agent-workspaces/<name>/` | The agent's workspace and git history (one commit per run) |
| `~/Library/LaunchAgents/local.claude.agent.<name>.plist` | The launchd schedule |

## Safety

- **Permissions:** runs use auto mode, where a safety check reviews risky actions, plus a deny list (`rm -rf`, `git push`, `reset --hard`, `clean`, `sudo`).
- **Blocked actions:** the agent carries on without them and names what it needs under `needs you`; `run.log` lists them too. Do the step yourself, or open the agent's workspace in Claude Code and ask for it there.
- **Not a sandbox:** the check is a model's judgement and can miss things. Tools passed with `--allow` can skip it.
- **Timeouts:** a run over its time limit is killed. Processes it started keep running; the next run sees them and decides which to stop. They are stopped when the agent finishes or you stop it.
- **Commits:** junk, `.env` files and files over 5 MB are never committed, including tracked files that grow past it.
- **Budget overshoot:** the budget is checked before each run, so one run can go past it.
