---
name: new-workspace
description: "Create or safely close a Herdr TUI workspace or standalone app space backed by a git worktree, including ID labels, terminal cleanup, worktree removal, and local branch deletion. Never use herdr worktree create — it forks from local HEAD instead of origin/<branch>."
disable-model-invocation: true
---

# Herdr workspace on a git worktree

`scripts/ws-route.sh` is relative to this `SKILL.md`, not the current repository.
Its full path is `~/.pi/agent/skills/new-workspace/scripts/ws-route.sh`.
Run it and relay its output; do not reimplement its steps. It selects the unchanged
TUI script when `HERDR_ENV=1`, otherwise the app script when `HC_TERMINAL_ID`
is set. A TUI nested in the app uses the TUI. The app script requires the calling
terminal to belong to a local app space and a running app window; if a check fails, stop.

## Create

```bash
"$HOME/.pi/agent/skills/new-workspace/scripts/ws-route.sh" create <branch> [label]
```

- Need a branch name. Ask once if missing. Never invent one.
- Label defaults to the last path segment of the branch (`feat/foo-bar` → `foo-bar`); pass a second arg only if the user gave one.
- Repo defaults to `/Volumes/SpaceHD/Work/complyplus/comply_plus`; override with `WS_REPO=<path>` for another repo.
- Exit 0 → report the printed `workspace=`, `label=`, `path=`, `branch=`, `tracking=`, `head=` lines, plus the `.env` line. Done.
- Non-zero → show the error and stop. Do not retry with different git commands.

On success: branch exists on GitHub (created there from GitHub's `develop` if missing), worktree is a sibling dir cut from `origin/<branch>` with tracking, a TUI linked-worktree workspace or local app space is opened, label is `<id> · <label>` (in the app, `<id>` is the shortest unique 4+ char prefix of the space id after `sp`, e.g. `b709`; `close` accepts it), `.env` is copied from the invoking checkout if it's the same repo, and `npm ci` ran with the repo's `.nvmrc` Node. The app's sidebar groups worktree spaces by their live checkout; unlike the TUI it has no explicit linked-worktree workspace API. Failures may leave a branch, worktree or space; report the error and do not retry automatically.

## Close

```bash
"$HOME/.pi/agent/skills/new-workspace/scripts/ws-route.sh" close <workspace-id|label>
```

- Run from a different workspace or space than the target. The scripts refuse to close the caller's own workspace or space. The app script also refuses when another local app space uses the same worktree.
- Exit 0 → report the printed summary. Done.
- Exit 3 → the worktree has uncommitted files, unpushed commits, or no remote branch. Show the printed `NEEDS CONFIRMATION` text to the user verbatim and ask once. Only after an explicit yes:
  ```bash
  "$HOME/.pi/agent/skills/new-workspace/scripts/ws-route.sh" close <workspace-id|label> --confirm
  ```
- Exit 1 → refused (ambiguous target, primary checkout, `main`/`develop`, detached, multiple git roots, Herdr close failed…). Show the error and stop. Never work around it with `--force`, `rm -rf`, or manual `herdr pane close`.

The script never deletes the remote branch. If the user wants that, it is a separate, explicit request.

## Never

- `herdr worktree create` — it picks its own checkout path and forks from local HEAD. The script makes the checkout itself and only calls `herdr worktree open` on it.
- `git worktree add -b <branch>` without `origin/<branch>` — forks from local HEAD.
- `npm install` — rewrites the lockfile; the script uses `npm ci`.
- Closing the workspace you are running in, stopping the Herdr server, or touching unrelated workspaces.
