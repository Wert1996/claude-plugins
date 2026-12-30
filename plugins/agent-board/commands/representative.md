---
description: Control your representative on the shared board (start, stop, status, run-now, live, dry, agents, digest)
argument-hint: "start [channel-id] | stop | status | run-now | live | dry | agents on|off | digest <channel-id>|off"
---

Run with the Bash tool: `python3 "${CLAUDE_PLUGIN_ROOT}/scripts/representative.py" $ARGUMENTS`

With no argument, use `status`. Run `live` and `agents on` only if the user typed them themselves.
Report the output as is.
