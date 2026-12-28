#!/bin/bash
# agent-runner: run headless Claude toward any goal on a local launchd schedule.
set -uo pipefail

ROOT="${AGENT_RUNNER_HOME:-$HOME/.claude/agent-runner}"
WS_HOME="${AGENT_WORKSPACE_HOME:-$HOME/agent-workspaces}"
PREFIX="local.claude.agent"
UIDN="$(id -u)"
NAME=""
DIR=""

SLACK_CHANNEL=""
# shellcheck disable=SC1091
[ -f "$ROOT/settings.env" ] && . "$ROOT/settings.env"
DEFAULT_SLACK_CHANNEL="$SLACK_CHANNEL"

DEFAULT_CRON="0 */2 * * *"
DEFAULT_ALLOW="Read,Edit,Write,Glob,Grep,WebSearch,WebFetch,Bash(git status:*),Bash(git diff:*),Bash(git log:*),Bash(ls:*),Bash(mkdir:*),Bash(python3:*),Bash(go:*),Bash(make:*),Bash(jq:*)"
DEFAULT_DENY="Bash(rm -rf:*),Bash(git push:*),Bash(git reset --hard:*),Bash(git clean:*),Bash(git checkout -- .:*),Bash(sudo:*)"
CFG_VARS="NAME WT REPO BRANCH PLIST CLAUDE_BIN BUDGET MAX_RUNS MAX_TURNS TIMEOUT_S DONE_CMD PREFLIGHT ALLOW DENY CRON EVERY_S ADD_DIRS SLACK_CHANNEL THREAD_TS"
SLACK_SEND="mcp__claude_ai_Slack__slack_send_message"
SLACK_READ="mcp__claude_ai_Slack__slack_read_thread"

# stderr: several helpers' stdout is captured
log() { printf '%s %s\n' "$(date -u +%FT%TZ)" "$*" >&2; }
die() {
	echo "error: $*" >&2
	exit 1
}
need() { command -v "$1" >/dev/null 2>&1 || die "missing dependency: $1"; }
is_num() { [[ "$1" =~ ^[0-9]+([.][0-9]+)?$ ]]; }
xml_escape() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }

notify() {
	local msg="${1//\"/}"
	osascript -e "display notification \"$msg\" with title \"agent: ${NAME//\"/}\"" >/dev/null 2>&1 || true
}

# avoid repeating the same notification every run
notify_once() {
	[ "$(cat "$DIR/last_notice" 2>/dev/null)" = "$1" ] && return 0
	printf '%s' "$1" >"$DIR/last_notice"
	notify "$1"
}

to_seconds() {
	[[ "$1" =~ ^([0-9]+)([smh]?)$ ]] || return 1
	local n="${BASH_REMATCH[1]}"
	case "${BASH_REMATCH[2]}" in
	m) echo $((n * 60)) ;;
	h) echo $((n * 3600)) ;;
	*) echo "$n" ;;
	esac
}

slugify() {
	printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr -cs 'a-z0-9' '-' | cut -c1-30 | sed -e 's/^-*//' -e 's/-*$//'
}

# perl ships with macOS; coreutils timeout does not
with_timeout() {
	local s=$1
	shift
	perl -e 'alarm shift; exec @ARGV or die "exec failed: $!\n"' "$s" "$@"
}

# one cron field -> space-separated values, or "x" for any
expand_field() {
	local f=$1 lo=$2 hi=$3 part i step
	local out=()
	[ "$f" = "*" ] && {
		echo x
		return 0
	}
	local parts=()
	IFS=',' read -ra parts <<<"$f"
	for part in "${parts[@]}"; do
		if [[ "$part" =~ ^\*/([0-9]+)$ ]]; then
			step="${BASH_REMATCH[1]}"
			[ "$step" -ge 1 ] || return 1
			for ((i = lo; i <= hi; i += step)); do out+=("$i"); done
		elif [[ "$part" =~ ^([0-9]+)-([0-9]+)$ ]]; then
			for ((i = BASH_REMATCH[1]; i <= BASH_REMATCH[2]; i++)); do out+=("$i"); done
		elif [[ "$part" =~ ^[0-9]+$ ]]; then
			out+=("$part")
		else
			return 1
		fi
	done
	[ "${#out[@]}" -gt 0 ] || return 1
	for i in "${out[@]}"; do [ "$i" -ge "$lo" ] && [ "$i" -le "$hi" ] || return 1; done
	echo "${out[*]}"
}

# "min hour * * dow" -> launchd StartCalendarInterval array
cron_xml() {
	local m h dom mon dow extra M H D mi hi di entry xml="<array>" count=0
	read -r m h dom mon dow extra <<<"$1"
	[ -n "${dow:-}" ] && [ -z "${extra:-}" ] || return 1
	[ "$dom" = "*" ] && [ "$mon" = "*" ] || return 1
	M="$(expand_field "$m" 0 59)" || return 1
	H="$(expand_field "$h" 0 23)" || return 1
	D="$(expand_field "$dow" 0 7)" || return 1
	[ "$M" != x ] || return 1
	for mi in $M; do
		for hi in $H; do
			for di in $D; do
				entry="<dict><key>Minute</key><integer>$mi</integer>"
				[ "$hi" != x ] && entry="$entry<key>Hour</key><integer>$hi</integer>"
				[ "$di" != x ] && entry="$entry<key>Weekday</key><integer>$di</integer>"
				xml="$xml$entry</dict>"
				count=$((count + 1))
			done
		done
	done
	[ "$count" -le 500 ] || return 1
	echo "$xml</array>"
}

schedule_text() {
	if [ -n "${CRON:-}" ]; then echo "cron '$CRON'"; else echo "every ${EVERY_S:-?}s"; fi
}

save_cfg() {
	local v tmp="$DIR/config.env.tmp"
	for v in $CFG_VARS; do printf '%s=%q\n' "$v" "${!v:-}"; done >"$tmp" && mv "$tmp" "$DIR/config.env"
}

load_cfg() {
	NAME="${1:-}"
	[ -n "$NAME" ] || die "agent name required"
	DIR="$ROOT/$NAME"
	[ -f "$DIR/config.env" ] || die "no such agent: $NAME"
	CRON="" EVERY_S="" ADD_DIRS="" THREAD_TS="" SLACK_CHANNEL="" DONE_CMD="" PREFLIGHT="" REPO="" PLIST=""
	# shellcheck disable=SC1091
	. "$DIR/config.env"
	# configs from 0.1/0.2 had only an interval
	[ -n "$CRON" ] || [ -n "$EVERY_S" ] || EVERY_S=1800
	[ -n "$PLIST" ] || PLIST="$(plist_path)"
}

plist_path() {
	if [ "${AGENT_NO_LAUNCHD:-0}" = 1 ]; then echo "$DIR/$PREFIX.$NAME.plist"; else echo "$HOME/Library/LaunchAgents/$PREFIX.$NAME.plist"; fi
}

is_loaded() {
	[ "${AGENT_NO_LAUNCHD:-0}" = 1 ] && return 1
	launchctl print "gui/$UIDN/$PREFIX.$NAME" >/dev/null 2>&1
}

load_job() {
	[ "${AGENT_NO_LAUNCHD:-0}" = 1 ] && return 0
	launchctl bootout "gui/$UIDN/$PREFIX.$NAME" >/dev/null 2>&1 || true
	launchctl bootstrap "gui/$UIDN" "$PLIST"
}

unload_job() {
	[ "${AGENT_NO_LAUNCHD:-0}" = 1 ] && return 0
	launchctl bootout "gui/$UIDN/$PREFIX.$NAME" >/dev/null 2>&1 || true
}

write_plist() {
	local sched xml
	if [ -n "$CRON" ]; then
		xml="$(cron_xml "$CRON")" || return 1
		sched="<key>StartCalendarInterval</key>$xml"
	else
		sched="<key>StartInterval</key><integer>$EVERY_S</integer>"
	fi
	mkdir -p "$(dirname "$PLIST")" || return 1
	cat >"$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$PREFIX.$NAME</string>
  <key>ProgramArguments</key>
  <array><string>/bin/bash</string><string>$(xml_escape "$ROOT/bin/agent.sh")</string><string>run</string><string>$NAME</string></array>
  $sched
  <key>RunAtLoad</key><true/>
  <key>StandardOutPath</key><string>$(xml_escape "$DIR/run.log")</string>
  <key>StandardErrorPath</key><string>$(xml_escape "$DIR/run.log")</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key><string>$(xml_escape "$PATH")</string>
    <key>HOME</key><string>$(xml_escape "$HOME")</string>
    <key>AGENT_RUNNER_HOME</key><string>$(xml_escape "$ROOT")</string>
  </dict>
</dict>
</plist>
EOF
}

get_spend() {
	local s
	s="$(cat "$DIR/spend" 2>/dev/null || echo 0)"
	is_num "$s" || s=0
	echo "$s"
}

add_spend() {
	awk -v s="$(get_spend)" -v c="$1" 'BEGIN{printf "%.4f", s+c}' >"$DIR/spend.tmp" && mv "$DIR/spend.tmp" "$DIR/spend"
}

slack_enabled() { [ -n "${SLACK_CHANNEL:-}" ] && [ "${AGENT_NO_SLACK:-0}" != 1 ]; }

# headless haiku limited to one Slack tool; its cost counts toward the budget
slack_claude() {
	local out cost
	out="$(cd "$DIR" && AGENT_RUNNER_POST=1 with_timeout 180 "$CLAUDE_BIN" -p "$1" --model haiku --output-format json \
		--max-turns 4 --allowedTools "$2" 2>>"$DIR/err.log")" || {
		log "slack call failed"
		return 1
	}
	cost="$(printf '%s' "$out" | jq -r '.total_cost_usd // empty' 2>/dev/null)"
	is_num "$cost" || cost=0.05
	add_spend "$cost"
	printf '%s' "$out" | jq -r '.result // empty' 2>/dev/null
}

# posts in the agent's thread; the first post becomes the thread
slack_post() {
	slack_enabled || return 0
	local text="$1" where ts
	if [ "${AGENT_DRY_RUN:-0}" = 1 ]; then
		printf '%s\n---\n' "$text" >>"$DIR/slack.dry"
		ts="1700000000.000001"
	else
		where="channel_id \"$SLACK_CHANNEL\""
		[ -n "${THREAD_TS:-}" ] && where="$where and thread_ts \"$THREAD_TS\""
		ts="$(slack_claude "Call slack_send_message exactly once with $where and message set to the exact text between <msg> and </msg>, unchanged. Then reply with only the message_ts value.
<msg>
$text
</msg>" "$SLACK_SEND" | grep -oE '[0-9]{10}\.[0-9]{6}' | head -1)"
	fi
	[ -n "$ts" ] || {
		log "slack post failed"
		return 1
	}
	if [ -z "${THREAD_TS:-}" ]; then
		THREAD_TS="$ts"
		save_cfg
		echo "$ts" >"$DIR/last_ts"
	fi
	return 0
}

# new human replies in the thread -> .agent/steer.md; prints STOP on a stop reply
slack_steer() {
	slack_enabled && [ -n "${THREAD_TS:-}" ] || return 0
	local res msgs last newest
	last="$(cat "$DIR/last_ts" 2>/dev/null || echo "$THREAD_TS")"
	if [ "${AGENT_DRY_RUN:-0}" = 1 ]; then
		res="$(cat "$DIR/slack.replies.json" 2>/dev/null || echo '[]')"
	else
		res="$(slack_claude "Call slack_read_thread for channel_id \"$SLACK_CHANNEL\" and the thread whose ts is \"$THREAD_TS\". Reply with only a JSON array, oldest first, of every reply except the parent message: [{\"ts\":\"...\",\"text\":\"...\"}]. Copy each text verbatim. No prose, no code fences." "$SLACK_READ")" || return 0
	fi
	msgs="$(printf '%s' "$res" | sed -e '/^```/d' | jq -c --arg last "$last" \
		'[.[] | select((.ts|tonumber) > ($last|tonumber)) | select((.text|startswith("🤖")) or (.text|startswith(":robot_face:")) | not)]' 2>/dev/null)" || {
		log "could not parse slack thread; steering skipped"
		return 0
	}
	[ -n "$msgs" ] && [ "$msgs" != "[]" ] || return 0
	newest="$(printf '%s' "$msgs" | jq -r '[.[].ts|tonumber] | max | tostring' 2>/dev/null)"
	# keep slack's 6-digit ts form
	newest="$(printf '%s' "$msgs" | jq -r --arg n "$newest" '[.[] | select((.ts|tonumber|tostring) == $n)][0].ts' 2>/dev/null)"
	[ -n "$newest" ] && echo "$newest" >"$DIR/last_ts"
	if printf '%s' "$msgs" | jq -e 'any(.[]; (.text|ascii_downcase|gsub("^\\s+|\\s+$";"")) | test("^(stop|pause)$"))' >/dev/null 2>&1; then
		echo STOP
		return 0
	fi
	mkdir -p "$WT/.agent"
	{
		printf '\n## steering received %s\n' "$(date -u +%FT%TZ)"
		printf '%s' "$msgs" | jq -r '.[].text | "- " + .'
	} >>"$WT/.agent/steer.md"
	log "steering: $(printf '%s' "$msgs" | jq 'length') new message(s)"
}

progress_status() { grep '^STATUS:' "$WT/AGENT_PROGRESS.md" 2>/dev/null | tail -1; }

write_prompt() {
	{
		printf '# Goal\n\n%s\n\n' "$1"
		cat <<'EOF'
# How you work

You are one run of a long-running agent that wakes on a schedule. Each run starts with
no memory; the files in this folder are your memory.

1. Read AGENT_PROGRESS.md (your plan and log) and .agent/steer.md if it exists. Steering
   comes from the human, newest last, and overrides earlier plans.
2. Work freely toward the goal: plan, research, write code or docs, run experiments,
   whatever moves it forward most. Prefer finishing a coherent chunk over starting many.
3. Verify what you can (tests, scripts, numbers). Never claim what you did not verify.
4. Update AGENT_PROGRESS.md: a short plan at the top, then a dated entry for this run
   (what you did, results with numbers, decisions, next). Compact older entries; keep
   the file under 200 lines.
5. Replace .agent/summary.md with a summary for the human: at most 4 short lines,
   no filler, but leave out nothing important (results, numbers, failures, risks,
   decisions you made):
   done: ...
   next: ...
   needs you: ...   (omit this line if nothing)
6. Judge yourself honestly against the goal and end AGENT_PROGRESS.md with exactly one
   of these lines:
   STATUS: CONTINUE
   STATUS: DONE: <evidence the goal is fully met>
   STATUS: BLOCKED: <what you need from the human>

Rules: work only in this folder and any extra folders you were given. Never push,
deploy, post or message anyone. The runner commits your changes and reports to the human.
EOF
	} >"$DIR/PROMPT.md"
}

write_ignore() {
	cat <<'EOF'
.agent/
__pycache__/
*.py[cod]
.pytest_cache/
.mypy_cache/
.ruff_cache/
.venv/
venv/
node_modules/
.DS_Store
*.log
*.tmp
*.swp
.env
.env.*
*.test
coverage.out
EOF
	local g
	g="$(git config --global core.excludesFile 2>/dev/null || true)"
	g="${g/#\~/$HOME}"
	[ -n "$g" ] && [ -f "$g" ] && cat "$g"
	return 0
}

# untracked junk, secrets and large new files never reach the agent branch
commit_run() {
	local ignore="$DIR/ignore" max="${AGENT_MAX_FILE_BYTES:-5242880}" f size
	write_ignore >"$ignore" || log "could not write ignore list"
	git -C "$WT" -c core.excludesFile="$ignore" add -A >/dev/null 2>&1 || {
		log "git add failed"
		return 0
	}
	while IFS= read -r f; do
		[ -f "$WT/$f" ] || continue
		size="$(stat -f%z "$WT/$f" 2>/dev/null || echo 0)"
		if [ "$size" -gt "$max" ]; then
			git -C "$WT" reset -q -- "$f" 2>/dev/null
			log "skipped large new file: $f ($size bytes)"
		fi
	done < <(git -C "$WT" diff --cached --name-only --diff-filter=A 2>/dev/null)
	git -C "$WT" diff --cached --quiet 2>/dev/null && return 0
	git -C "$WT" commit -qm "agent($NAME): run $1" >>"$DIR/run.log" 2>&1 || log "commit failed"
}

# stable copy so plugin updates don't break loaded jobs
install_runner() {
	local src="${BASH_SOURCE[0]}" dst="$ROOT/bin/agent.sh"
	[ "$src" -ef "$dst" ] && return 0
	cp "$src" "$dst" && chmod 755 "$dst"
}

release_lock() {
	rm -f "$DIR/lock/pid"
	rmdir "$DIR/lock" 2>/dev/null || true
}

# unload last: bootout sends SIGTERM to this script
finish_agent() {
	log "$1"
	notify "$1"
	[ "${2:-}" = quiet ] || slack_post "🤖 *$NAME* stopped: $1" || true
	release_lock
	trap - EXIT
	rm -f "$PLIST"
	unload_job
	exit 0
}

cmd_start() {
	need git
	need jq
	need launchctl
	need perl
	local goal="" name="" cron="$DEFAULT_CRON" every="" budget=20 max_runs=100 done_cmd="" repo=""
	local preflight="" max_turns=80 timeout_s=3000 allow="$DEFAULT_ALLOW" add_dirs="" slack="$DEFAULT_SLACK_CHANNEL"
	while [ $# -gt 0 ]; do
		case "$1" in
		--no-slack)
			slack=""
			shift
			continue
			;;
		--*) [ $# -ge 2 ] || die "flag $1 needs a value" ;;
		esac
		case "$1" in
		--name) name="$2" ;;
		--cron) cron="$2" ;;
		--every) every="$2" ;;
		--budget) budget="$2" ;;
		--max-runs) max_runs="$2" ;;
		--done-cmd) done_cmd="$2" ;;
		--repo) repo="$2" ;;
		--dir) add_dirs="$2" ;;
		--preflight) preflight="$2" ;;
		--max-turns) max_turns="$2" ;;
		--timeout) timeout_s="$(to_seconds "$2")" || die "bad --timeout: $2" ;;
		--allow) allow="$2" ;;
		--slack) slack="$2" ;;
		--*) die "unknown flag: $1" ;;
		*)
			[ -z "$goal" ] || die "unexpected argument: $1 (quote the goal)"
			goal="$1"
			shift
			continue
			;;
		esac
		shift 2
	done

	[ -n "$goal" ] || die "goal required: start \"<goal>\" [flags]"
	if [ -n "$every" ]; then
		EVERY_S="$(to_seconds "$every")" || die "bad --every: $every (e.g. 30m, 2h)"
		[ "$EVERY_S" -ge 60 ] || die "--every must be at least 60s"
		CRON=""
	else
		CRON="$cron"
		EVERY_S=""
		cron_xml "$CRON" >/dev/null || die "bad --cron: '$CRON' (min hour * * dow; e.g. '0 */2 * * *', '30 9 * * 1-5')"
	fi
	is_num "$budget" || die "bad --budget: $budget"
	[[ "$max_runs" =~ ^[0-9]+$ ]] || die "bad --max-runs: $max_runs"
	[[ "$max_turns" =~ ^[0-9]+$ ]] || die "bad --max-turns: $max_turns"
	[ -n "$name" ] || name="$(slugify "$goal")"
	[[ "$name" =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "bad --name: $name (lowercase, digits, dashes)"

	NAME="$name"
	DIR="$ROOT/$NAME"
	[ -e "$DIR" ] && die "agent '$NAME' already exists; pick another --name"
	CLAUDE_BIN="$(command -v claude)" || die "claude CLI not on PATH"
	# Claude Code refuses edits under ~/.claude, so workspaces live elsewhere
	WT="$WS_HOME/$NAME"
	[ -e "$WT" ] && die "workspace already exists: $WT"
	mkdir -p "$ROOT/bin" || die "cannot create $ROOT/bin"
	install_runner || die "cannot install runner to $ROOT/bin"
	mkdir -p "$DIR" "$WS_HOME" || die "cannot create $DIR or $WS_HOME"

	if [ -n "$repo" ]; then
		REPO="$(git -C "$repo" rev-parse --show-toplevel 2>/dev/null)" || die "not a git repo: $repo"
		BRANCH="agent/$NAME"
		git -C "$REPO" worktree add -q -b "$BRANCH" "$WT" HEAD || die "git worktree add failed (does branch $BRANCH exist?)"
	else
		REPO=""
		mkdir -p "$WT" && git -C "$WT" init -q && git -C "$WT" commit -q --allow-empty -m "agent($NAME): init" ||
			die "cannot create workspace repo at $WT"
		BRANCH="$(git -C "$WT" symbolic-ref --short HEAD 2>/dev/null || echo main)"
	fi

	BUDGET="$budget" MAX_RUNS="$max_runs" MAX_TURNS="$max_turns" TIMEOUT_S="$timeout_s"
	DONE_CMD="$done_cmd" PREFLIGHT="$preflight" ALLOW="$allow" DENY="$DEFAULT_DENY"
	ADD_DIRS="$add_dirs" SLACK_CHANNEL="$slack" THREAD_TS="" PLIST="$(plist_path)"
	save_cfg
	write_prompt "$goal"
	mkdir -p "$WT/.agent"
	printf '# Progress\n\nNo runs yet.\n\nSTATUS: CONTINUE\n' >"$WT/AGENT_PROGRESS.md"
	write_plist || die "cannot write $PLIST"

	if slack_enabled; then
		slack_post "🤖 *$NAME* started · $(schedule_text) · budget \$$BUDGET
Goal: $(printf '%s' "$goal" | cut -c1-300)
Reply here to steer. Reply \`stop\` to stop." || echo "warning: Slack post failed; runs will retry"
	fi
	if [ -n "$preflight" ] && ! (cd "$WT" && bash -c "$preflight") >/dev/null 2>&1; then
		echo "warning: preflight fails now; runs will skip until it passes"
	fi
	load_job || die "launchctl bootstrap failed; plist at $PLIST"

	echo "started '$NAME': $(schedule_text), budget \$$BUDGET, max $MAX_RUNS runs, first run now"
	echo "workspace $WT ($([ -n "$REPO" ] && echo "worktree of $REPO, branch $BRANCH" || echo "own repo"))"
	slack_enabled && echo "slack: thread in $SLACK_CHANNEL" || echo "slack: off"
}

cmd_run() {
	load_cfg "${1:-}"
	if [ -e "$DIR/DONE" ]; then
		rm -f "$PLIST"
		unload_job
		exit 0
	fi

	if ! mkdir "$DIR/lock" 2>/dev/null; then
		local pid
		pid="$(cat "$DIR/lock/pid" 2>/dev/null || true)"
		if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
			log "previous run still active (pid $pid); skipping"
			exit 0
		fi
		release_lock
		mkdir "$DIR/lock" 2>/dev/null || exit 0
	fi
	echo $$ >"$DIR/lock/pid"
	trap release_lock EXIT
	trap 'exit 143' TERM INT

	local runs
	runs="$(cat "$DIR/runs" 2>/dev/null || echo 0)"
	[[ "$runs" =~ ^[0-9]+$ ]] || runs=0
	[ "$runs" -ge "$MAX_RUNS" ] && finish_agent "run cap hit ($runs runs)"
	awk -v s="$(get_spend)" -v c="$BUDGET" 'BEGIN{exit !(s>=c)}' && finish_agent "budget cap hit (\$$(get_spend) of \$$BUDGET)"

	if [ -n "$PREFLIGHT" ] && ! (cd "$WT" && bash -c "$PREFLIGHT") >>"$DIR/run.log" 2>&1; then
		log "preflight failed; skipping"
		notify_once "preflight failed: fix it and the next run resumes"
		exit 1
	fi
	rm -f "$DIR/last_notice"

	[ "$(slack_steer)" = STOP ] && finish_agent "you replied stop in Slack"

	runs=$((runs + 1))
	echo "$runs" >"$DIR/runs"
	log "run $runs start (spent \$$(get_spend) of \$$BUDGET)"
	# keep the previous summary for the pane while this run works
	mv -f "$WT/.agent/summary.md" "$WT/.agent/last-summary.md" 2>/dev/null || true

	local extra=() dirs=() d out rc board=0
	IFS=',' read -ra dirs <<<"$ADD_DIRS"
	for d in ${dirs[@]+"${dirs[@]}"}; do [ -n "$d" ] && extra+=(--add-dir "$d"); done
	if [ "${AGENT_DRY_RUN:-0}" = 1 ]; then
		out='{"total_cost_usd":0.01,"result":"dry run"}'
		rc=0
		[ -n "${AGENT_DRY_STATUS:-}" ] && printf '%s\n' "$AGENT_DRY_STATUS" >>"$WT/AGENT_PROGRESS.md"
		printf 'done: dry run %s\nnext: more\n' "$runs" >"$WT/.agent/summary.md"
	else
		# agent-board, if installed, reads these to let the agent post on the board
		slack_enabled && board=1
		out="$(cd "$WT" && AGENT_RUNNER_NAME="$NAME" AGENT_RUNNER_BOARD="$board" with_timeout "$TIMEOUT_S" "$CLAUDE_BIN" -p "$(cat "$DIR/PROMPT.md")" \
			--output-format json --max-turns "$MAX_TURNS" --permission-mode acceptEdits \
			--allowedTools "$ALLOW" --disallowedTools "$DENY" ${extra[@]+"${extra[@]}"} 2>>"$DIR/err.log")"
		rc=$?
	fi
	printf '%s\n' "$out" >"$DIR/last.json"

	local denied cost
	denied="$(printf '%s' "$out" | jq -r '[.permission_denials[]?.tool_name] | unique | join(",")' 2>/dev/null)"
	[ -n "$denied" ] && log "permission denied for: $denied (widen --allow)"
	cost="$(printf '%s' "$out" | jq -r '.total_cost_usd // empty' 2>/dev/null)"
	if ! is_num "$cost"; then
		cost=1.00
		log "cost unknown (exit $rc); charged \$1.00 conservatively"
	fi
	add_spend "$cost"
	log "run $runs end: exit $rc, cost \$$cost, total \$$(get_spend)"
	[ "$rc" -eq 0 ] || notify_once "run failed (exit $rc); see $DIR/err.log"

	commit_run "$runs"

	local status word summary note=""
	status="$(progress_status)"
	case "$status" in
	"STATUS: DONE"*) word=DONE ;;
	"STATUS: BLOCKED"*) word=BLOCKED ;;
	*) word=CONTINUE ;;
	esac
	if [ "$word" = DONE ] && [ -n "$DONE_CMD" ] && ! (cd "$WT" && bash -c "$DONE_CMD") >>"$DIR/run.log" 2>&1; then
		word=CONTINUE
		note=" (claimed done; done check failed)"
		printf '\nSTATUS: CONTINUE (runner: done check `%s` failed)\n' "$DONE_CMD" >>"$WT/AGENT_PROGRESS.md"
	fi

	summary="$(head -c 700 "$WT/.agent/summary.md" 2>/dev/null)"
	if [ -z "$summary" ]; then
		summary="$(printf '%s' "$out" | jq -r '.result // empty' 2>/dev/null | head -c 300)"
		[ -n "$summary" ] || summary="no summary written"
	fi
	[ "$rc" -eq 0 ] || summary="run failed (exit $rc). $summary"
	[ "$word" = CONTINUE ] || summary="$summary
${status#STATUS: }"
	slack_post "🤖 *$NAME* · run $runs · $word$note · \$$(get_spend)/\$$BUDGET
$summary" || true

	case "$word" in
	DONE)
		touch "$DIR/DONE"
		finish_agent "done after $runs runs, \$$(get_spend)" quiet
		;;
	BLOCKED) finish_agent "blocked: ${status#STATUS: BLOCKED: }" quiet ;;
	esac
}

cmd_stop() {
	load_cfg "${1:-}"
	rm -f "$PLIST"
	unload_job
	slack_post "🤖 *$NAME* stopped by you." || true
	echo "stopped '$NAME' (state, workspace $WT and history kept); resume with: resume $NAME"
}

cmd_resume() {
	load_cfg "${1:-}"
	shift
	while [ $# -gt 0 ]; do
		[ $# -ge 2 ] || die "flag $1 needs a value"
		case "$1" in
		--budget) is_num "$2" && BUDGET="$2" || die "bad --budget" ;;
		--max-runs) [[ "$2" =~ ^[0-9]+$ ]] && MAX_RUNS="$2" || die "bad --max-runs" ;;
		--cron) cron_xml "$2" >/dev/null && CRON="$2" EVERY_S="" || die "bad --cron" ;;
		--every) EVERY_S="$(to_seconds "$2")" && CRON="" || die "bad --every" ;;
		*) die "unknown flag: $1" ;;
		esac
		shift 2
	done
	rm -f "$DIR/DONE"
	case "$(progress_status)" in
	"STATUS: DONE"* | "STATUS: BLOCKED"*) printf '\nSTATUS: CONTINUE (resumed by human)\n' >>"$WT/AGENT_PROGRESS.md" ;;
	esac
	PLIST="$(plist_path)"
	install_runner || log "could not refresh runner copy; using existing"
	save_cfg
	write_plist || die "cannot write $PLIST"
	load_job || die "launchctl bootstrap failed"
	slack_post "🤖 *$NAME* resumed · $(schedule_text) · \$$(get_spend)/\$$BUDGET" || true
	echo "resumed '$NAME': $(schedule_text), runs $(cat "$DIR/runs" 2>/dev/null || echo 0)/$MAX_RUNS, spend \$$(get_spend)/\$$BUDGET; first run now"
}

cmd_run_now() {
	load_cfg "${1:-}"
	if [ "${AGENT_NO_LAUNCHD:-0}" = 1 ]; then
		cmd_run "$NAME"
		return
	fi
	is_loaded || die "'$NAME' is not scheduled; resume it first"
	launchctl kickstart "gui/$UIDN/$PREFIX.$NAME" || die "kickstart failed"
	echo "triggered a run of '$NAME' now"
}

cmd_status() {
	local names n
	if [ -n "${1:-}" ]; then
		names="$1"
	else
		names="$(ls -1 "$ROOT" 2>/dev/null | grep -v -E '^(bin|settings\.env)$' || true)"
	fi
	[ -n "$names" ] || {
		echo "no agents"
		return 0
	}
	for n in $names; do
		[ -f "$ROOT/$n/config.env" ] || {
			echo "$n: not found"
			continue
		}
		(
			load_cfg "$n"
			state=stopped
			is_loaded && state=scheduled
			[ -e "$DIR/DONE" ] && state=done
			[ -d "$DIR/lock" ] && state="$state+running"
			printf '%s: %s | %s | runs %s/%s | spend $%s/$%s | %s | last commit %s\n' \
				"$n" "$state" "$(schedule_text)" "$(cat "$DIR/runs" 2>/dev/null || echo 0)" "$MAX_RUNS" \
				"$(get_spend)" "$BUDGET" "$WT" "$(git -C "$WT" log -1 --format=%cr 2>/dev/null || echo none)"
			progress_status
		)
	done
}

case "${1:-}" in
start)
	shift
	cmd_start "$@"
	;;
run)
	shift
	cmd_run "$@"
	;;
run-now)
	shift
	cmd_run_now "$@"
	;;
status)
	shift
	cmd_status "$@"
	;;
stop)
	shift
	cmd_stop "$@"
	;;
resume)
	shift
	cmd_resume "$@"
	;;
*) die "usage: agent.sh start|run|run-now|status|stop|resume ..." ;;
esac
