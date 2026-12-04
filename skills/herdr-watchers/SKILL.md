---
name: herdr-watchers
description: Verify code changes against the persistent typecheck and dev-server watchers instead of running builds, and gate completion with a zero-error typecheck, new-errors-only lint, and focused test/long-command wrappers. Use when checking whether an edit compiles, hunting type or lint errors, running a test project, inspecting netlify function or server logs, running any long or chatty command, gating work as done, or when a watcher looks stale, missing, or needs restarting.
---

# herdr watcher panes

Two long-running processes run in a herdr `watch` tab for this worktree. Read
their output; never spawn your own build, `tsc`, or dev server. A full build here
costs minutes; an incremental rebuild costs ~1s.

```bash
. "$(git rev-parse --show-toplevel)/scripts/dev/watcher-lib.sh"
# $LOGS/tsc.log          tsc -b --watch (app, netlify, common, node, test)
# $LOGS/netlify.log      netlify dev
# $PORTS_FILE            $DEV_PORT $VITE_PORT
```

The path carries a hash of the absolute worktree root, so two checkouts sharing
a directory name still get separate logs. `scripts/dev/watcher-lib.sh` is the
single definition of that path, the selected ports, and what "ready" means;
prefer the scripts over recomputing them.

## 0. Verify the watchers exist before applying any of this

```bash
scripts/dev/watchers.sh status   # exit 0 = every watcher up; exit 1 = something is down
scripts/dev/watchers.sh          # start whatever is not running (herdr only)
```

Sections 0-2 only apply when `status` exits 0. A fresh clone, CI, a plain
terminal, or a machine without herdr will report `STOPPED` — there is nothing to
read, so fall back to ordinary one-shot checks and say which you used.

Sections 3-4 are one-shot wrappers with no watcher dependency: they work in a
plain terminal and in CI, and are the fallback referred to above.

`status` reports `ready`, `starting`, or `STOPPED`, and only `ready` counts.
Readiness means usable, not merely launched: tsc must have completed a compile
block, and netlify must be listening on `$DEV_PORT` _from this worktree_ (the
owning process's cwd is checked, since a port number alone is machine-global).
Another checkout's watchers can never vouch for this one. Both scripts resolve
paths from the git root, so they work from any subdirectory.

Inside herdr (`$HERDR_ENV` is `1`), `watchers.sh` with no argument starts what is
missing. It is safe to re-run: it skips whatever is already alive, so it can
never duplicate a watcher or collide on a port. Outside herdr it cannot create
panes and will print the manual command instead — do not silently substitute a
full build.

## Require zero type errors

The `tsc -b --watch` solution watcher must finish with zero errors across `tsconfig.app.json`, `tsconfig.netlify.json`, `tsconfig.common.json`, `tsconfig.node.json`, and `tsconfig.test.json`. `scripts/dev/tsc-check.sh` checks its single log and rejects every current error, including errors present when the watcher started.

A log line containing `Found 0 errors` is insufficient on its own. The script also checks watcher health and rejects incomplete compilations. Use `--after` to require a result newer than your edit.

The watcher covers `src/`, `common/`, `netlify/`, `tests/`, and `vite.config.ts`, `vitest.config.ts`, and `playwright.config.ts`. It does not cover `scripts/`, unimported `report-definitions/` files, or `supabase/functions/`. Verify uncovered files separately.

## 1. Require a fresh zero-error result

Capture the compile-block count **before** editing. `--after N` waits until the count advances and requires the watcher to be settled and clean.
Without `--after`, a check that lands before the rebuild starts reads the old
settled state and reports a pass:

```bash
# Capture from a SETTLED state. --blocks fails while a rebuild is running,
# because a count taken mid-rebuild names a block that is already obsolete: that
# rebuild finishing would satisfy --after without ever compiling your edit.
before=""
for _ in $(seq 40); do
  before=$(scripts/dev/tsc-check.sh --blocks) && break
  sleep 2
done
[ -n "$before" ] || echo "no settled compilation - typecheck cannot be established"

# ... make the edit ...

for _ in $(seq 40); do
  scripts/dev/tsc-check.sh --after "$before"; rc=$?
  [ "$rc" -ne 2 ] && break     # 0 = clean, 1 = type errors (printed)
  sleep 2                       # 2 = no new block yet, or mid-rebuild
done
```

If the capture never succeeds, or the check is still returning 2 after the loop,
report that the typecheck could not be established. Do not treat a timeout as a
pass. Passing an empty or malformed `--after` token is rejected rather than ignored,
so a failed capture cannot silently disable the check.

- exit `0` — the latest completed compilation has zero type errors.
- exit `1` — the latest completed compilation has type errors; diagnostics are printed.
- exit `2` — **not a pass.** The watcher is dead, has not finished its first
  compile, or is mid-rebuild. A dead watcher's log keeps its last output forever
  and a partial rebuild has an incomplete error list, so the script refuses to
  answer rather than certify either.

If the count does not advance, the watcher has not verified your edit. Changes outside its coverage need a separate check; do not imply they were checked.

Never use `herdr pane wait-output --match` against a watcher pane: it reruns
continuously, so an old line matches instantly and reads as a false green.

## 2. Server and function logs

`netlify.log` does not reprint history, so a byte offset works directly:

```bash
before=$(wc -c < "$LOGS/netlify.log")
curl -s "http://localhost:$DEV_PORT/api/<function>" >/dev/null
tail -c "+$((before + 1))" "$LOGS/netlify.log"
```

Requests, auth context, and status codes all appear there.

## 3. Gate completion with one-shot runs

The watcher is the fast inner loop. The verdict is a fresh process run after your
last relevant edit; a passing run with no later edits in its scope already
counts. Never claim work is complete on the strength of a clean typecheck alone
— the watcher does not cover `scripts/`, unimported `report-definitions/` files, or `supabase/functions/`, and it does not execute the code.

**Lint: report new warnings only.** Lint still has a committed warning baseline. Unlike typechecking, this gate reports findings beyond that baseline:

```bash
npm run lint:new        # scripts/dev/lint-new-warnings.sh
```

- exit `0` — no warnings beyond `scripts/dev/lint-baseline.tsv`.
- exit `1` — yours, printed as `+N  file  rule` with sample locations.
- exit `2` — **not a pass.** oxlint crashed, its output could not be parsed, the
  baseline is missing, or the run reported zero findings against a non-empty
  baseline. A broken config lints nothing, which is indistinguishable from a
  clean tree, so the gate refuses rather than certifying it.

The baseline stores `(file, rule)` counts, not positions, so line shifts are
free but an added occurrence still trips. Only re-baseline (`--update`) for a
deliberate burn-down or rule change, and commit it with the change.

**Tests — run the narrowest project covering the change.** Project names live in
`vitest.config.ts`; the wrapper uses Vitest's `agent` reporter and drops the
per-worker jsdom warnings, turning a green `str-ui` run from 80 lines into 6:

```bash
scripts/dev/vitest-summary.sh str-ui
scripts/dev/vitest-summary.sh cdr-validation cdr-backend cdr-ui
```

Failures print in full — the compression only removes passing noise. A wrong
project name prints the valid list instead of a stack trace.

**Before a PR**, run the whole gate once: `npm run lint:ci` (new warnings +
design-token rules). For STR definition changes also run
`npm run verify:str:definitions`, which is chatty enough to belong in §4.

## 4. Long, chatty commands

Anything whose full output you do not need — `npm ci`, `verify:str:definitions`,
`gen:fintrac`, migrations, a one-off build — goes through:

```bash
scripts/dev/run-quiet.sh -- npm run verify:str:definitions
scripts/dev/run-quiet.sh --lines 5 -- npm ci
scripts/dev/run-quiet.sh -- bash -c 'npm run test:cdr && npm run test:eftr'
```

Everything after `--` is an argv vector, executed directly rather than re-parsed
as a shell string, so quoting and spaces survive. Shell syntax — pipes, loops,
`&&`, redirection — needs an explicit `bash -c '...'`, as with `env` or `xargs`.

It prints the last `--lines` lines (default 40) and `[run-quiet] exit <rc>`, and
exits with the command's own status. Inside herdr it runs in a scratch pane so
the output never reaches this session at all; outside herdr it redirects to a
temp file and prints the same tail. The instruction is therefore identical in
both environments — unlike §0, there is nothing to check first.

A scratch pane is also the only pane where output matching is trustworthy: it
starts empty, so a match cannot come from a previous run. On timeout the script
reports exit `2` rather than the command's status, which is **not** a pass.

## 5. Restarting

Restart only after `npm install`, or edits to `tsconfig*.json`, `vite.config.ts`,
or `vitest.config.ts`. It is not a routine step: it discards incremental state and requires a cold compilation.

To restart, stop the process in its pane (`herdr pane send-keys <pane-id> ctrl+c`)
and run `scripts/dev/watchers.sh`, which restarts only what is missing.

Restarting does not change the zero-error requirement. The gate rejects errors in the first compilation after a restart. Fix regressions instead of restarting to hide them.

## Without Herdr

Run `npx tsc -b --watch` for persistent typechecking, or `npm run typecheck` once. `tsc-check.sh` needs the watcher log and cannot verify a standalone process. Run `npm run dev:functions` for the full-stack app. `scripts/dev/run-quiet.sh` and `scripts/dev/vitest-summary.sh` work without Herdr.
