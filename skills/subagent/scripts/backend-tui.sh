# shellcheck shell=bash
# Herdr TUI backend for subagent.sh: the `herdr` CLI only. Sourced, never run.
# Contract (same names in backend-app.sh):
#   be_spawn <agent> <model> <thinking>  print backend= handle= pane= direction= session_dir= lines
#   be_send <agent> <message>            submit and wait until the turn settles (die on failure)
#   be_status <agent>                    print idle|working|done|blocked|error|exited|unknown
#   be_session_file <agent>              print the pi session .jsonl path (or nothing)
#   be_screen <agent>                    print recent screen text
#   be_is_live <agent>                   exit 0 when the agent is running
#   be_close <pane> <handle>             close it (refuses the caller)
# Uses from subagent.sh: die, TURN_TIMEOUT_S.

be_is_live() {
  herdr agent list 2>/dev/null | jq -e --arg a "$1" '.result.agents[]? | select((.name // .agent_name) == $a)' >/dev/null 2>&1
}

be_spawn() {
  local agent=$1 model=$2 thinking=$3
  if be_is_live "$agent"; then
    die "agent '$agent' is already running"
  fi

  local dir="right"
  if [ -n "${HERDR_PANE_ID:-}" ]; then
    dir=$(herdr pane layout --pane "$HERDR_PANE_ID" 2>/dev/null | jq -r --arg p "$HERDR_PANE_ID" '
      (.result.layout.panes[]? | select(.pane_id == $p) | .rect | if .width >= (.height * 2) then "right" else "down" end) // "right"
    ' || echo "right")
    [ "$dir" = "down" ] || dir="right"
  fi

  local split_out pane
  split_out=$(herdr pane split --current --direction "$dir" --cwd "$PWD" --no-focus)
  pane=$(jq -er '.result.pane.pane_id' <<<"$split_out") || die "failed to read pane_id from: $split_out"

  local out="" started=0
  for _ in $(seq 30); do
    if out=$(herdr agent start "$agent" --kind pi --pane "$pane" --timeout 120000 -- \
      --model "$model" --thinking "$thinking" --exclude-tools ask_user_question 2>&1); then
      started=1
      break
    fi
    if grep -q "agent_pane_busy" <<<"$out"; then
      sleep 1
      continue
    fi
    break
  done

  if [ "$started" -ne 1 ]; then
    herdr pane close "$pane" >/dev/null 2>&1 || true
    die "failed to start $agent in $pane: $out"
  fi

  printf 'backend=tui\nhandle=%s\npane=%s\ndirection=%s\nsession_dir=\n' "$pane" "$pane" "$dir"
}

be_send() {
  local agent=$1 message=$2 out=""
  if ! out=$(herdr agent prompt "$agent" "$message" --wait --timeout $((TURN_TIMEOUT_S * 1000)) 2>&1); then
    if grep -Eq "timeout|agent_prompt_stalled" <<<"$out"; then
      local st
      st=$(herdr agent get "$agent" 2>/dev/null | jq -r '.result.agent.agent_status // "unknown"' || echo "unknown")
      if [ "$st" = "working" ]; then
        herdr agent wait "$agent" --timeout $((TURN_TIMEOUT_S * 1000)) >/dev/null \
          || die "$agent still not idle after wait; do not re-send the prompt, run 'herdr agent wait' again"
      fi
    else
      die "herdr agent prompt failed for $agent: $out"
    fi
  fi
}

be_status() {
  local info
  info=$(herdr agent get "$1" 2>/dev/null) || die "cannot inspect agent '$1'"
  jq -r '.result.agent.agent_status // "unknown"' <<<"$info"
}

be_session_file() {
  herdr agent get "$1" 2>/dev/null | jq -r '.result.agent.agent_session.value // ""' || true
}

be_screen() {
  herdr agent read "$1" --source recent-unwrapped --lines 200 2>/dev/null | jq -r '.result.output // .result.text // .' 2>/dev/null \
    || herdr agent read "$1" --source recent-unwrapped --lines 200
}

be_close() {
  local pane=$1
  [ "$pane" != "${HERDR_PANE_ID:-}" ] || die "refusing to close caller pane ($pane)"
  herdr pane close "$pane" >/dev/null
}
