# shellcheck shell=bash
# Herdr app backend for subagent.sh: `hc` (herdr-core) + `herdr-app` only. Sourced, never run.
# Same contract as backend-tui.sh. Uses from subagent.sh: die, state_get, STATE_DIR, TURN_TIMEOUT_S.
# The sub-agent is addressed by its hc terminal address (state `handle`), not its name.

app_handle() {
  local h
  h=$(state_get "$1" handle) || die "no state for '$1'"
  printf '%s\n' "$h"
}

app_caller_pane() {
  herdr-app ls | jq -r --arg t "$HC_TERMINAL_ID" '[.spaces[].tabs[].terminals[] | select(.terminal == $t) | .pane][0] // ""'
}

be_is_live() {
  local h
  h=$(state_get "$1" handle) || return 1
  [ "$(hc get "$h" 2>/dev/null | jq -r '.state // ""')" = live ]
}

be_spawn() {
  local agent=$1 model=$2 thinking=$3
  local me
  me=$(app_caller_pane)
  [ -n "$me" ] || die "caller terminal $HC_TERMINAL_ID has no pane in the Herdr app"

  # Same geometry rule as the TUI backend, on the caller terminal's cells.
  local dir
  dir=$(hc get "$HC_TERMINAL_ID" | jq -r 'if (.cols // 0) >= ((.rows // 0) * 2) then "right" else "down" end')

  local session_dir="$STATE_DIR/$agent/sessions"
  rm -rf "$session_dir"
  mkdir -p "$session_dir"

  # Explicit cwd: the split otherwise inherits the caller pane's cwd, which may differ from $PWD.
  local argv
  argv=$(jq -cn --arg d "$PWD" --arg m "$model" --arg t "$thinking" --arg sd "$session_dir" \
    '["sh","-c","cd \"$1\" && shift && exec \"$@\"","sh",$d,"pi","--model",$m,"--thinking",$t,"--exclude-tools","ask_user_question","--session-dir",$sd]')

  local prev_focus split_out pane handle
  prev_focus=$(herdr-app status 2>/dev/null | jq -r '.focused_pane // ""' || true)
  split_out=$(herdr-app do pane.split --direction "$dir" --pane "$me" --argv "$argv" 2>&1) || die "pane.split failed: $split_out"
  pane=$(jq -er '.pane' <<<"$split_out") || die "failed to read pane from: $split_out"
  handle=$(jq -er '.terminal' <<<"$split_out") || die "failed to read terminal from: $split_out"
  # pane.split focuses the new pane; give focus back (the TUI backend uses --no-focus).
  [ -z "$prev_focus" ] || herdr-app do pane.focus --pane "$prev_focus" >/dev/null 2>&1 || true

  local out status
  out=$(hc wait "$handle" --timeout 120 2>&1) || true
  status=$(hc get "$handle" 2>/dev/null | jq -r '.status.state // "unknown"' || echo unknown)
  if [ "$status" != idle ]; then
    herdr-app do pane.close --pane "$pane" >/dev/null 2>&1 || true
    hc rm "$handle" >/dev/null 2>&1 || true
    die "failed to start $agent in $pane ($handle): status=$status $out"
  fi

  printf 'backend=app\nhandle=%s\npane=%s\ndirection=%s\nsession_dir=%s\n' "$handle" "$pane" "$dir" "$session_dir"
}

be_send() {
  local agent=$1 message=$2 handle out rc=0
  handle=$(app_handle "$agent")
  out=$(hc send --wait --timeout "$TURN_TIMEOUT_S" "$handle" "$message" 2>&1) || rc=$?
  [ "$rc" -ne 9 ] || return 0   # blocked: nothing was sent; the read reports status=blocked
  [ "$rc" -eq 0 ] || die "hc send failed for $agent ($handle): $out"
  [ "$(jq -r '.started // false' <<<"$out")" = true ] \
    || die "$agent did not start the turn; run 'subagent.sh read $agent' before deciding, do not re-send blindly: $out"

  # hc wait checks in on timeouts and messages; keep waiting within one TURN_TIMEOUT_S budget.
  local status deadline remaining
  status=$(jq -r '.wait.status // "unknown"' <<<"$out")
  deadline=$(( $(date +%s) + TURN_TIMEOUT_S ))
  while [ "$status" = working ]; do
    remaining=$(( deadline - $(date +%s) ))
    [ "$remaining" -gt 0 ] \
      || die "$agent still working after ${TURN_TIMEOUT_S}s; do not re-send the prompt, run 'hc wait $handle' then 'subagent.sh read $agent'"
    out=$(hc wait "$handle" --timeout "$remaining" 2>&1) || die "hc wait failed for $handle: $out"
    status=$(jq -r '.status // "unknown"' <<<"$out")
    [ "$(jq -r '.exit_code // ""' <<<"$out")" = "" ] || return 0
  done
}

be_status() {
  local handle info
  handle=$(app_handle "$1")
  info=$(hc get "$handle" 2>/dev/null) || die "cannot inspect agent '$1' ($handle)"
  jq -r 'if .state == "finished" then "exited" else (.status.state // "unknown") end' <<<"$info"
}

be_session_file() {
  local dir
  dir=$(state_get "$1" session_dir) || return 0
  # shellcheck disable=SC2012 # the folder holds only pi's own timestamped *.jsonl names
  ls -t "$dir"/*.jsonl 2>/dev/null | head -1 || true
}

be_screen() {
  local handle
  handle=$(app_handle "$1")
  hc read "$handle" --lines 200 2>/dev/null || true
}

be_close() {
  local pane=$1 handle=$2
  [ "$handle" != "${HC_TERMINAL_ID:-}" ] || die "refusing to close caller terminal ($handle)"
  [ "$pane" != "$(app_caller_pane)" ] || die "refusing to close caller pane ($pane)"
  herdr-app do pane.close --pane "$pane" >/dev/null 2>&1 || hc kill "$handle" >/dev/null 2>&1 || true
  local _i
  for _i in $(seq 20); do
    hc rm "$handle" >/dev/null 2>&1 && break
    sleep 0.5
  done
  ! hc get "$handle" >/dev/null 2>&1 || die "terminal $handle did not end; check 'hc get $handle'"
}
