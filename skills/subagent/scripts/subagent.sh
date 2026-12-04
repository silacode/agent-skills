#!/usr/bin/env bash
# Deterministic pi sub-agent lifecycle helper for Herdr (TUI: HERDR_ENV=1) and the Herdr app (hc: HC_TERMINAL_ID).
# Backend-neutral logic lives here; backend-tui.sh / backend-app.sh hold the only herdr / hc calls.
#   subagent.sh parse    [yolo] [--model|-m <model>] [--thinking|-t <level>] <task...>
#   subagent.sh phases   <slug>                         phases in plans/<slug>.md (none: "1")
#   subagent.sh spawn    <slug> <phase> [model] [thinking]
#   subagent.sh delegate <agent>                        canonical "execute" prompt
#   subagent.sh fix      <agent> <round>                canonical fix-round prompt (round 1-3)
#   subagent.sh answer   <agent> <answers>              canonical answers prompt
#   subagent.sh prompt   <agent> <message>              raw prompt (transient-error resume only)
#   subagent.sh read     <agent>
#   subagent.sh close    <agent|pane-id>
# prompt-like commands and read exit 0 done, 2 question/blocked, 1 error.
# <agent> is sub-<slug>-p<phase>, as printed by spawn.
set -euo pipefail

DEFAULT_MODEL=${SUBAGENT_DEFAULT_MODEL:-openrouter/meta/muse-spark-1.3}
DEFAULT_THINKING=${SUBAGENT_DEFAULT_THINKING:-xhigh}
SETTINGS_FILE=${PI_SETTINGS_FILE:-"$HOME/.pi/agent/settings.json"}
STATE_DIR=${SUBAGENT_STATE_DIR:-"${TMPDIR:-/tmp}"/pi-subagent}
STATE_DIR=${STATE_DIR//\/\//\/}
# shellcheck disable=SC2034 # used by the sourced backend-*.sh
TURN_TIMEOUT_S=3600
MAX_FIX_ROUNDS=3
PHASE_HEADING='^## Phase [0-9]+(:.*)?$'

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
BE=""

die() { printf 'error: %s\n' "$*" >&2; exit 1; }

# tui wins when both are set: the herdr TUI flow stays exactly as before.
detect_backend() {
  if [ "${HERDR_ENV:-}" = 1 ]; then echo tui
  elif [ -n "${HC_TERMINAL_ID:-}" ] && command -v hc >/dev/null && command -v herdr-app >/dev/null; then echo app
  else die "not inside Herdr (HERDR_ENV != 1) or the Herdr app (HC_TERMINAL_ID unset)"
  fi
}

load_backend() {
  BE=$(detect_backend)
  # shellcheck source=/dev/null
  . "$SCRIPT_DIR/backend-$BE.sh"
}

valid_thinking() {
  case "$1" in
    off|minimal|low|medium|high|xhigh|max) return 0 ;;
    *) return 1 ;;
  esac
}

# Resolve a model selector (with optional :thinking suffix) against enabledModels and pi --list-models.
# Prints "<provider/id>\t<thinking>" on stdout.
resolve_model_and_thinking() {
  local raw_model=${1:-$DEFAULT_MODEL} explicit_thinking=${2:-}
  local model=$raw_model thinking=$DEFAULT_THINKING

  if [[ "$model" == *:* ]]; then
    local suffix=${model##*:}
    if valid_thinking "$suffix"; then
      model=${model%:*}
      thinking=$suffix
    fi
  fi
  [ -n "$explicit_thinking" ] && thinking=$explicit_thinking
  valid_thinking "$thinking" || die "invalid thinking level '$thinking' (expected: off|minimal|low|medium|high|xhigh|max)"

  local resolved=""
  if [ -f "$SETTINGS_FILE" ]; then
    resolved=$(jq -r --arg m "$model" '
      (.enabledModels // []) as $list
      | ($list | map(select(. == $m))) as $exact
      | if ($exact | length) == 1 then $exact[0]
        else
          ($list | map(select(endswith("/" + $m)))) as $suffix
          | if ($suffix | length) == 1 then $suffix[0]
            else ""
            end
        end
    ' "$SETTINGS_FILE" 2>/dev/null || true)
  fi

  if [ -z "$resolved" ]; then
    local search_term=$model
    [[ "$model" == */* ]] && search_term=${model#*/}
    local catalog
    catalog=$(pi --list-models "$search_term" 2>/dev/null | awk 'NR > 1 && NF >= 2 { print $1 "/" $2 "\t" $2 }')
    if [[ "$model" == */* ]]; then
      resolved=$(awk -F'\t' -v m="$model" '$1 == m { print $1; exit }' <<<"$catalog")
    else
      local matches
      matches=$(awk -F'\t' -v m="$model" '$2 == m { print $1 }' <<<"$catalog")
      if [ -n "$matches" ] && [ "$(wc -l <<<"$matches" | tr -d ' ')" = 1 ]; then
        resolved=$matches
      elif [ -n "$matches" ]; then
        die "ambiguous model '$model'; specify provider/model ($(paste -sd, - <<<"$matches"))"
      fi
    fi
  fi

  [ -n "$resolved" ] || die "unknown or unauthenticated model '$model' (check 'pi --list-models')"
  printf '%s\t%s\n' "$resolved" "$thinking"
}

# ---------- plan file & naming ----------

valid_slug() { [[ "$1" =~ ^[a-z0-9][a-z0-9-]{0,23}$ ]] || die "invalid slug '$1' (must match [a-z0-9][a-z0-9-]{0,23})"; }

plan_file() {
  local root
  root=$(git rev-parse --show-toplevel 2>/dev/null) || die "not inside a git repository"
  printf '%s/plans/%s.md\n' "$root" "$1"
}

need_plan() {
  local f
  f=$(plan_file "$1")
  [ -f "$f" ] || die "plan file not found: $f"
  printf '%s\n' "$f"
}

# Phase numbers from '## Phase N' / '## Phase N: title' headings; a plan without them is phase 1.
plan_phases() {
  local f=$1 nums
  nums=$(grep -E "$PHASE_HEADING" "$f" | sed -E 's/^## Phase ([0-9]+).*/\1/' || true)
  if [ -z "$nums" ]; then echo 1; return; fi
  local expected=1 n
  for n in $nums; do
    [ "$n" -eq "$expected" ] || die "phase headings in $f must be '## Phase 1', '## Phase 2', ... in order (found $n, expected $expected)"
    expected=$((expected + 1))
  done
  paste -sd' ' - <<<"$nums"
}

plan_is_phased() { grep -Eq "$PHASE_HEADING" "$1"; }

has_heading() { grep -Eq "^## $2[[:space:]]*$" "$1"; }

# sub-<slug>-p<N> -> "<slug>\t<N>"
split_agent() {
  [[ "$1" =~ ^sub-([a-z0-9][a-z0-9-]{0,23})-p([0-9]+)$ ]] || die "invalid agent '$1' (expected sub-<slug>-p<phase>, as printed by spawn)"
  printf '%s\t%s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
}

# ---------- state (one file per agent) ----------

state_file() { printf '%s/%s.env\n' "$STATE_DIR" "$1"; }

state_get() {
  local f key=$2
  f=$(state_file "$1")
  [ -f "$f" ] || return 1
  sed -n "s/^$key=//p" "$f" | head -1
}

need_state() { state_get "$1" backend >/dev/null || die "no state for '$1' (was it spawned by subagent.sh? state dir: $STATE_DIR)"; }


# An agent spawned under the other backend is invisible from here: treat it as not live.
is_live() {
  [ "$(state_get "$1" backend 2>/dev/null)" = "$BE" ] && be_is_live "$1"
}

need_agent() {
  need_state "$1"
  local be
  be=$(state_get "$1" backend)
  [ "$be" = "$BE" ] || die "$1 was spawned in the Herdr $be backend; run this from there"
}

# ---------- commands ----------

cmd_parse() {
  load_backend
  local mode=normal raw_model="" raw_thinking=""
  while [ $# -gt 0 ]; do
    case "$1" in
      yolo|YOLO|--yolo) mode=yolo; shift ;;
      --model|-m)
        [ $# -ge 2 ] || die "$1 requires a model argument"
        raw_model=$2; shift 2 ;;
      --model=*) raw_model=${1#*=}; shift ;;
      --thinking|-t)
        [ $# -ge 2 ] || die "$1 requires a thinking level"
        raw_thinking=$2; shift 2 ;;
      --thinking=*) raw_thinking=${1#*=}; shift ;;
      --) shift; break ;;
      *) break ;;
    esac
  done

  local task="$*"
  [ -n "${task// /}" ] || die "missing task description"

  local resolved model thinking
  resolved=$(resolve_model_and_thinking "${raw_model:-$DEFAULT_MODEL}" "$raw_thinking")
  IFS=$'\t' read -r model thinking <<<"$resolved"

  printf 'backend=%s\nmode=%s\nmodel=%s\nthinking=%s\ntask=%s\n' "$BE" "$mode" "$model" "$thinking" "$task"
}

cmd_phases() {
  local slug=${1:?usage: subagent.sh phases <slug>}
  valid_slug "$slug"
  local plan phases
  plan=$(need_plan "$slug")
  phases=$(plan_phases "$plan")
  printf 'phases=%s\n' "$phases"
}

cmd_spawn() {
  local slug=${1:?usage: subagent.sh spawn <slug> <phase> [model] [thinking]}
  local phase=${2:?usage: subagent.sh spawn <slug> <phase> [model] [thinking]}
  local raw_model=${3:-$DEFAULT_MODEL} raw_thinking=${4:-}
  load_backend
  valid_slug "$slug"
  [[ "$phase" =~ ^[1-9][0-9]?$ ]] || die "invalid phase '$phase' (1-99)"

  local plan phases
  plan=$(need_plan "$slug")
  phases=$(plan_phases "$plan")
  grep -qw -- "$phase" <<<"$phases" || die "phase $phase not in $plan (phases: $phases)"
  if [ "$phase" -gt 1 ]; then
    has_heading "$plan" "Phase $((phase - 1)) handoff" || die "append '## Phase $((phase - 1)) handoff' to $plan before spawning phase $phase"
  fi

  local agent="sub-$slug-p$phase"
  # One sub-agent at a time per plan: the previous phase must be closed first.
  local f other
  for f in "$STATE_DIR/sub-$slug-p"*.env; do
    [ -f "$f" ] || continue
    other=$(basename "$f" .env)
    if is_live "$other"; then
      die "$other is still running; close it first (subagent.sh close $other)"
    fi
  done

  local resolved model thinking
  resolved=$(resolve_model_and_thinking "$raw_model" "$raw_thinking")
  IFS=$'\t' read -r model thinking <<<"$resolved"

  mkdir -p "$STATE_DIR"
  local info
  info=$(be_spawn "$agent" "$model" "$thinking")
  printf 'agent=%s\nslug=%s\nphase=%s\n%s\nmodel=%s\nthinking=%s\n' \
    "$agent" "$slug" "$phase" "$info" "$model" "$thinking" | tee "$(state_file "$agent")"
}

# Read the sub-agent's latest state and output (prefers session JSONL over screen-scraping).
# Prints metadata header + "---" + body, and returns:
#   0 = done/idle without QUESTION:
#   2 = blocked or contains QUESTION:
#   1 = error/aborted/exited
read_agent_turn() {
  local agent=$1
  local status session_file handle stop_reason="unknown" error_msg="" body=""
  status=$(be_status "$agent")
  session_file=$(be_session_file "$agent")
  handle=$(state_get "$agent" handle)

  if [ "$status" != "blocked" ] && [ -n "$session_file" ] && [ -f "$session_file" ]; then
    local last_msg
    last_msg=$(jq -s -c '
      [ .[] | select(.type == "message" and .message.role == "assistant") ] | last // empty
    ' "$session_file" 2>/dev/null || true)
    if [ -n "$last_msg" ]; then
      stop_reason=$(jq -r '.message.stopReason // "unknown"' <<<"$last_msg")
      error_msg=$(jq -r '.message.errorMessage // ""' <<<"$last_msg")
      body=$(jq -r '[ .message.content[]? | select(.type == "text") | .text ] | join("\n")' <<<"$last_msg")
    fi
  fi

  [ -n "$body" ] || body=$(be_screen "$agent")

  printf 'agent=%s\nbackend=%s\nhandle=%s\nstatus=%s\nstop_reason=%s\nsession=%s\n' \
    "$agent" "$BE" "$handle" "$status" "$stop_reason" "$session_file"
  [ -n "$error_msg" ] && printf 'error_message=%s\n' "$error_msg"
  printf -- '---\n%s\n' "$body"

  if [ "$status" = "blocked" ] || grep -Eq '^[[:space:]]*QUESTION:' <<<"$body"; then
    return 2
  fi
  if [ "$stop_reason" = "error" ] || [ "$stop_reason" = "aborted" ] || [ "$status" = "error" ] || [ "$status" = "exited" ]; then
    return 1
  fi
  return 0
}

send_prompt() {
  local agent=$1 message=$2
  load_backend
  need_agent "$agent"
  be_send "$agent" "$message"
  read_agent_turn "$agent"
}

cmd_delegate() {
  local agent=${1:?usage: subagent.sh delegate <agent>}
  local slug phase plan scope parts
  parts=$(split_agent "$agent")
  IFS=$'\t' read -r slug phase <<<"$parts"
  plan=$(need_plan "$slug")
  if plan_is_phased "$plan"; then
    scope="Execute only the '## Phase $phase' section of plans/$slug.md. Read the plan's Goal, Context and constraints, and every '## Phase N handoff' section, first; earlier phases are done, later phases are not yours."
  else
    scope="Execute the plan in plans/$slug.md exactly."
  fi
  send_prompt "$agent" "$scope Read every file and guide it lists first. Stay in scope. Run its Verification commands. Finish with a report: DONE or NOT DONE, files changed, each acceptance criterion with pass/fail, checks run with outcomes, anything skipped and why. If you need a decision the plan does not answer, stop and end your turn with one line per question starting with QUESTION:, listing the options you see."
}

cmd_fix() {
  local agent=${1:?usage: subagent.sh fix <agent> <round>} round=${2:?usage: subagent.sh fix <agent> <round>}
  local slug phase plan heading parts
  parts=$(split_agent "$agent")
  IFS=$'\t' read -r slug phase <<<"$parts"
  [[ "$round" =~ ^[1-9]$ ]] && [ "$round" -le "$MAX_FIX_ROUNDS" ] || die "fix round must be 1-$MAX_FIX_ROUNDS (got '$round'); after round $MAX_FIX_ROUNDS stop and report"
  plan=$(need_plan "$slug")
  if plan_is_phased "$plan"; then heading="Phase $phase fix round $round"; else heading="Fix round $round"; fi
  has_heading "$plan" "$heading" || die "append '## $heading' to $plan before sending the fix prompt"
  send_prompt "$agent" "Read the '$heading' section of plans/$slug.md. Fix only those items, re-run the Verification commands, then report in the same format. Ask any question with a QUESTION: line as before."
}

cmd_answer() {
  local agent=${1:?usage: subagent.sh answer <agent> <answers>}
  local answers=${2:?usage: subagent.sh answer <agent> <answers>}
  split_agent "$agent" >/dev/null
  send_prompt "$agent" "Answers: $answers. Continue executing your assigned part of the plan and finish with the same report."
}

cmd_prompt() {
  local agent=${1:?usage: subagent.sh prompt <agent> <message>}
  local message=${2:?usage: subagent.sh prompt <agent> <message>}
  send_prompt "$agent" "$message"
}

cmd_read() {
  local agent=${1:?usage: subagent.sh read <agent>}
  load_backend
  need_agent "$agent"
  read_agent_turn "$agent"
}

cmd_close() {
  local target=${1:?usage: subagent.sh close <agent|pane-id>}
  load_backend
  if state_get "$target" backend >/dev/null; then
    need_agent "$target"
    local pane
    pane=$(state_get "$target" pane)
    be_close "$pane" "$(state_get "$target" handle)"
    rm -f "$(state_file "$target")"
    printf 'closed=%s\npane=%s\n' "$target" "$pane"
  elif [ "$BE" = tui ]; then
    be_close "$target" "$target"   # back-compat: a raw TUI pane ID
    printf 'closed=%s\npane=%s\n' "$target" "$target"
  else
    die "no state for '$target' (pass the agent name printed by spawn)"
  fi
}

case "${1:-}" in
  parse)    shift; cmd_parse "$@" ;;
  phases)   shift; cmd_phases "$@" ;;
  spawn)    shift; cmd_spawn "$@" ;;
  delegate) shift; cmd_delegate "$@" ;;
  fix)      shift; cmd_fix "$@" ;;
  answer)   shift; cmd_answer "$@" ;;
  prompt)   shift; cmd_prompt "$@" ;;
  read)     shift; cmd_read "$@" ;;
  close)    shift; cmd_close "$@" ;;
  *)        die "usage: subagent.sh {parse|phases|spawn|delegate|fix|answer|prompt|read|close} ..." ;;
esac
