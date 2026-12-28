---
description: Control your representative on the shared board (start, stop, status, run-now, live, dry)
argument-hint: "start [channel-id] | stop | status | run-now | live | dry"
---

Run with the Bash tool: `python3 "${CLAUDE_PLUGIN_ROOT}/scripts/representative.py" $ARGUMENTS`

With no argument, use `status`. Run `live` only if the user typed it themselves.
Report the output as is.
