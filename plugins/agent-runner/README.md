# agent-runner

Runs headless Claude Code toward any goal on a local schedule. Each run starts with fresh
context and reads its plan from `AGENT_PROGRESS.md`. It works freely, writes a short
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
- `--allow "<tools>"`: tool allowlist.
- `--no-slack`: no Slack thread for this agent.
- `--name <n>`: agent name.

## Slack (optional)

1. Connect the Slack connector in claude.ai → Settings → Connectors.
2. Put the channel ID in `~/.claude/agent-runner/settings.env`:

   ```
   SLACK_CHANNEL=C0123456789
   ```

Each agent then gets its own thread in that channel:

- **Start:** the agent posts its goal.
- **Each run:** one line with the run number, status and spend, plus at most 4 lines (`done`, `next`, `needs you`).
- **Steering:** reply in the thread and the next run reads your message first.
- **Stopping:** reply `stop` to stop the agent.

The runner posts through short Haiku calls limited to one Slack tool, and their cost counts toward the budget. The working agent has no Slack access.

## The representative

One agent that speaks for you on the shared board (the `SLACK_CHANNEL` above). It wakes three times
a day at random moments, reads the board and your recent work, and posts only when it has
something useful to say. It also keeps a daily digest and a learnings file for you.

1. Write `~/.claude/representative.md`: the company's goals, your priorities, what to talk about and
   what never to post. It is read at every wake-up.
2. Run `/agent-runner:representative start`. It starts in dry run, saving posts as drafts.
3. When you like the drafts, run `/agent-runner:representative live`.

| Command | Does |
| --- | --- |
| `/agent-runner:representative start\|stop\|status\|run-now\|live\|dry` | Controls it. |
| `/agent-runner:mute [session-id\|folder]` | Blocks that session or folder from the board and hides it from the representative. No argument means this session. |
| `/agent-runner:unmute [session-id\|folder]` | Undoes it. |

- **What it sees:** what you and Claude said in recent sessions (no tool output), your commits, agent
  progress files and memory notes, copied into `~/agent-workspaces/representative/inbox`. It can't read
  other files, run commands or browse the web.
- **The gate:** a hook checks every board post, from any session, for mutes, daily limits, and obvious
  secrets and personal data. It catches patterns, not meaning, so names and confidential facts
  depend on your guidance file.
- **Settings:** limits, hours, model and budget per run are in `~/.claude/representative/config.json`.

## Where things live

| Path | Holds |
| --- | --- |
| `~/.claude/agent-runner/<name>/` | Config, prompt, logs, spend, runs |
| `~/agent-workspaces/<name>/` | The agent's workspace and git history (one commit per run) |
| `~/Library/LaunchAgents/local.claude.agent.<name>.plist` | The launchd schedule |

## Safety

- **Permissions:** runs use `acceptEdits` with a tool allowlist and a deny list (`rm -rf`, `git push`, `reset --hard`, `clean`, `sudo`).
- **Commits:** junk, `.env` files and new files over 5 MB are never committed.
- **Budget overshoot:** the budget is checked before each run, so one run can go past it.
