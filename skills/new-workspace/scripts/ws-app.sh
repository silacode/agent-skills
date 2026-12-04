#!/usr/bin/env bash
# Herdr workspace on a git worktree — deterministic create/close.
#   ws.sh create <branch> [label]              exit 0 ok, 1 error
#   ws.sh close  <workspace-id|label>          exit 0 done, 1 refused, 3 needs --confirm
#   ws.sh close  <workspace-id|label> --confirm
set -euo pipefail

REPO=${WS_REPO:-/Volumes/SpaceHD/Work/complyplus/comply_plus}

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
need_herdr() {
  [ -n "${HC_TERMINAL_ID:-}" ] || die "not inside herdr-core (HC_TERMINAL_ID unset)"
  local caller spaces
  caller=$(hc get "$HC_TERMINAL_ID") || die "cannot identify calling terminal"
  spaces=$(herdr-app ls) || die "cannot inspect the Herdr app"
  CALLER_SPACE=$(jq -er '.labels["herdr.space"] | strings | select(length > 0)' <<<"$caller") || die "calling terminal has no app space"
  jq -e --arg id "$CALLER_SPACE" --arg terminal "$HC_TERMINAL_ID" \
    '[.spaces[] | select(.id == $id and .machine == null) | .tabs[].terminals[] | select(.terminal == $terminal)] | length == 1' \
    <<<"$spaces" >/dev/null || die "calling terminal is not in a local app space"
}
remote_sha() { git -C "$1" ls-remote --heads origin "$2" | cut -f1; }

create() {
  local branch=${1:?usage: ws.sh create <branch> [label]} label=${2:-${1##*/}}
  need_herdr
  REPO=$(cd "$REPO" && pwd -P) || die "$REPO missing"
  [ "$(git -C "$REPO" rev-parse --show-toplevel)" = "$REPO" ] || die "$REPO is not a git repo root"
  local dir="$(dirname "$REPO")/$label"
  [ ! -e "$dir" ] || die "$dir already exists"
  ! git -C "$REPO" show-ref --verify --quiet "refs/heads/$branch" || die "local branch $branch already exists"

  # Branch must exist on GitHub; create it there from GitHub's develop if missing.
  local sha; sha=$(remote_sha "$REPO" "$branch")
  if [ -z "$sha" ]; then
    local base nwo
    base=$(git -C "$REPO" ls-remote origin refs/heads/develop | cut -f1)
    [ -n "$base" ] || die "origin has no develop branch"
    nwo=$(cd "$REPO" && gh repo view --json nameWithOwner -q .nameWithOwner)
    # Failure (incl. 422 race) falls through to the re-check below.
    gh api "repos/$nwo/git/refs" -f ref="refs/heads/$branch" -f sha="$base" >/dev/null || true
    sha=$(remote_sha "$REPO" "$branch")
    [ -n "$sha" ] || die "failed to create $branch on GitHub"
    echo "created $branch on GitHub from develop ($base)"
  fi

  git -C "$REPO" fetch --quiet origin "$branch"
  [ "$(git -C "$REPO" rev-parse "origin/$branch")" = "$sha" ] || die "origin/$branch moved during setup; rerun"
  git -C "$REPO" worktree add --track -b "$branch" "$dir" "origin/$branch" >/dev/null
  [ "$(git -C "$dir" rev-parse HEAD)" = "$sha" ] || die "worktree HEAD != GitHub $branch ($sha)"

  # Copy .env from the invoking checkout if it is a worktree of the same repo.
  local src
  src=$(git rev-parse --show-toplevel 2>/dev/null || true)
  if [ -n "$src" ] && [ -f "$src/.env" ] &&
     [ "$(git -C "$src" rev-parse --path-format=absolute --git-common-dir)" = \
       "$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir)" ]; then
    cp "$src/.env" "$dir/.env" && echo "copied .env from $src"
  else
    echo "skipped .env copy"
  fi

  local result wsid terminal cwd
  result=$(herdr-app do space.new --name "$label" --folder "$dir" --machine '')
  wsid=$(jq -er '.space | strings | select(length > 0)' <<<"$result") || die "no space id in: $result"
  terminal=$(jq -er '.terminal | strings | select(length > 0)' <<<"$result") || die "no terminal id in: $result"
  # App ids are 32 hex chars; label with the shortest unique prefix (min 4), like git short SHAs.
  local short
  short=$(herdr-app ls | jq -er --arg id "$wsid" '
    ($id | ltrimstr("sp")) as $hex | [.spaces[].id | select(. != $id) | ltrimstr("sp")] as $others
    | first(range(4; ($hex | length) + 1) | $hex[0:.] as $p | select(all($others[]; startswith($p) | not)) | $p)') \
    || die "cannot derive short id for $wsid"
  herdr-app do space.rename --id "$wsid" --name "$short · $label" >/dev/null
  herdr-app ls | jq -e --arg id "$wsid" --arg terminal "$terminal" --arg name "$short · $label" \
    '[.spaces[] | select(.id == $id and .machine == null and .name == $name) | .tabs[].terminals[] | select(.terminal == $terminal)] | length == 1' >/dev/null \
    || die "space $wsid or its terminal is not listed as expected; worktree remains at $dir"
  cwd=$(hc get "$terminal" | jq -er '.cwd | strings | select(length > 0)') || die "cannot inspect terminal $terminal; worktree remains at $dir"
  [ "$(git -C "$cwd" rev-parse --show-toplevel)" = "$dir" ] || die "terminal $terminal is not in $dir"

  (cd "$dir" && fnm exec npm ci >/dev/null)

  printf 'workspace=%s\nspace_id=%s\nlabel=%s · %s\npath=%s\nbranch=%s\ntracking=origin/%s\nhead=%s\n' \
    "$short" "$wsid" "$short" "$label" "$dir" "$branch" "$branch" "$sha"
}

close() {
  local target=${1:?usage: ws.sh close <workspace-id|label> [--confirm]} confirm=${2:-}
  need_herdr
  [ -z "$confirm" ] || [ "$confirm" = --confirm ] || die "unknown flag $confirm"

  local spaces matches wsid label terminals pane_count roots root terminal cwd
  spaces=$(herdr-app ls) || die "cannot inspect app spaces"
  matches=$(jq -c --arg t "$target" \
    '[.spaces[] | select(.machine == null and (.id==$t or .name==$t or (.name|sub("^[^·]+ · ";""))==$t or (.name|split(" · ")[0])==$t))]' <<<"$spaces")
  case $(jq length <<<"$matches") in
    0) die "no local space matches '$target'" ;;
    1) ;;
    *) die "ambiguous target '$target': $(jq -r '.[] | "\(.id)=\(.name)"' <<<"$matches" | paste -sd, -)" ;;
  esac
  wsid=$(jq -r '.[0].id' <<<"$matches")
  label=$(jq -r '.[0].name' <<<"$matches")
  [ "$wsid" != "$CALLER_SPACE" ] || die "refusing to close the space running this script ($wsid)"

  terminals=$(jq -r '.[0].tabs[].terminals[].terminal' <<<"$matches")
  [ -n "$terminals" ] || die "space has no terminals to identify its worktree"
  pane_count=$(printf '%s\n' "$terminals" | wc -l | tr -d ' ')
  roots=$(while IFS= read -r terminal; do
    cwd=$(hc get "$terminal" | jq -er '.cwd | strings | select(length > 0)') || die "cannot identify terminal $terminal directory"
    git -C "$cwd" rev-parse --show-toplevel || die "terminal $terminal is outside a git checkout"
  done <<<"$terminals" | sort -u) || die "could not inspect terminal directories"
  [ -n "$roots" ] && [ "$(grep -c . <<<"$roots")" -eq 1 ] || die "terminals resolve to zero or multiple git roots: ${roots:-<none>}"
  root=$roots

  local primary branch
  primary=$(dirname "$(git -C "$root" rev-parse --path-format=absolute --git-common-dir)")
  [ "$root" != "$primary" ] || die "$root is the primary checkout"
  git -C "$primary" worktree list --porcelain | grep -Fxq "worktree $root" || die "$root is not a registered worktree of $primary"
  branch=$(git -C "$root" symbolic-ref --quiet --short HEAD) || die "$root is detached"
  case $branch in main|develop) die "refusing to remove a $branch checkout" ;; esac

  local dirty ahead=0 remote_missing= summary=
  dirty=$(git -C "$root" status --porcelain)
  if [ -n "$(remote_sha "$root" "$branch")" ]; then
    git -C "$root" fetch --quiet origin "$branch"
    ahead=$(git -C "$root" rev-list --count "origin/$branch..HEAD")
  else
    remote_missing=1
  fi
  [ -z "$dirty" ] || summary="$summary, $(grep -c . <<<"$dirty") uncommitted/untracked files"
  [ "$ahead" -eq 0 ] || summary="$summary, $ahead local commits not on origin/$branch"
  [ -z "$remote_missing" ] || summary="$summary, no remote branch origin/$branch"
  summary=${summary#, }
  if [ -n "$summary" ] && [ "$confirm" != --confirm ]; then
    printf 'NEEDS CONFIRMATION\nWorkspace %s (%s) contains %s.\nContinuing will close all %s panes, permanently discard local changes, remove %s, and delete local branch %s. Remote branch origin/%s will not be deleted.\nRerun with --confirm after the user explicitly agrees.\n' \
      "$wsid" "$label" "$summary" "$pane_count" "$root" "$branch" "$branch"
    exit 3
  fi

  # A second visible space using this checkout must not lose its files.
  while IFS= read -r terminal; do
    [ -n "$terminal" ] || continue
    cwd=$(hc get "$terminal" | jq -er '.cwd | strings | select(length > 0)') || die "cannot inspect terminal $terminal"
    [ "$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null || true)" != "$root" ] \
      || die "another space uses $root (terminal $terminal)"
  done < <(jq -r --arg id "$wsid" '.spaces[] | select(.machine == null and .id != $id) | .tabs[].terminals[].terminal' <<<"$spaces")

  herdr-app do space.close --id "$wsid" --confirmed true >/dev/null || die "app space close failed; git state untouched"
  herdr-app ls | jq -e --arg id "$wsid" '[.spaces[] | select(.id==$id)] | length == 0' >/dev/null \
    || die "space $wsid still listed; git state untouched"
  git -C "$primary" worktree remove ${dirty:+--force} "$root" || die "worktree remove failed; local branch $branch kept"
  git -C "$primary" branch -D "$branch" >/dev/null
  ! git -C "$primary" worktree list --porcelain | grep -Fxq "worktree $root" || die "worktree still registered"
  [ ! -e "$root" ] || die "$root still exists"
  ! git -C "$primary" show-ref --verify --quiet "refs/heads/$branch" || die "local branch $branch still exists"

  local forced=no; [ -z "$dirty" ] || forced=yes
  printf 'closed=%s\nlabel=%s\npanes=%s\nremoved=%s\ndeleted_local_branch=%s\nforced=%s\nremote_branch=untouched\n' \
    "$wsid" "$label" "$pane_count" "$root" "$branch" "$forced"
}

case ${1:-} in
  create) shift; create "$@" ;;
  close)  shift; close "$@" ;;
  *) sed -n '2,5p' "$0" >&2; exit 1 ;;
esac
