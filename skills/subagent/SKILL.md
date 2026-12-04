---
name: subagent
description: "Plan a task, get user approval, then delegate execution to a Herdr pi sub-agent (defaults to openrouter/meta/muse-spark-1.3 at xhigh thinking; override with --model); verify its work independently and either close it or send fix-up instructions (max 3 rounds). YOLO mode (leading `yolo` argument) answers the sub-agent's questions instead of relaying them. Use when the user asks to delegate, hand off, or run a task through a sub-agent. Requires Herdr: the TUI (HERDR_ENV=1) or the Herdr app (HC_TERMINAL_ID set)."
disable-model-invocation: false
metadata:
  argument-hint: "[yolo] [--model <provider/id[:thinking]>] [--thinking <level>] <task>"
---

# Sub-agent: plan, delegate, verify, close

You are the planner and the reviewer. The sub-agent is the implementer. Never trust its report; verify the tree yourself.

`scripts/subagent.sh` is relative to this `SKILL.md` (`~/.pi/agent/skills/subagent/scripts/subagent.sh`). It owns argument parsing, naming, spawning, the exact prompt texts, waiting, reading, phase ordering, and closing. Use only its commands; do not reimplement its loops or write your own prompts to the sub-agent.

It picks the backend itself: the Herdr TUI (`HERDR_ENV=1`, `herdr` CLI) wins, else the Herdr app (`HC_TERMINAL_ID`, `hc` + `herdr-app`). Backend calls live only in `scripts/backend-tui.sh` and `scripts/backend-app.sh`. The flow below is identical for both. If a command fails, read `~/.pi/agent/skills/herdr/SKILL.md` (TUI) or `hc --skill` / `herdr-app --skill` (app).

## 0. Preflight & Parse

```bash
"$HOME/.pi/agent/skills/subagent/scripts/subagent.sh" parse <args...>
```

- Leading flags before `<task>` may appear in any order:
  - `yolo` / `--yolo` — enables **YOLO mode** (changes only step 3a; planning questions and plan approval stay the same).
  - `--model <model>` / `-m <model>` — full `provider/id`, a unique model ID from `enabledModels` / `pi --list-models` (e.g. `gpt-6-sol`), or `provider/id:thinking`. Defaults to `openrouter/meta/muse-spark-1.3`.
  - `--thinking <level>` / `-t <level>` — `off|minimal|low|medium|high|xhigh|max`. Defaults to `xhigh`.
- If the user asked in natural language (e.g. *"delegate this to a sub-agent with gpt-6-sol in yolo mode"*), pass the normalized flags (`yolo --model gpt-6-sol "<task>"`) to `parse`.
- Exit 0 prints `backend=`, `mode=`, `model=`, `thinking=`, `task=`.
- Non-zero (not inside Herdr, unknown/unauthenticated model, invalid thinking level, missing task): show the error and stop.

## 1. Plan

1. Read the task and the code it touches. Trace the real flow. Read the repo's `AGENTS.md` files for the area.
2. Ambiguous requirement you cannot default: ask the user now (one `ask_user_question` call), not after spawning.
3. Write the plan to `<repo-root>/plans/<slug>.md` (`git rev-parse --show-toplevel`). `<slug>` matches `[a-z0-9][a-z0-9-]{0,23}` (so `sub-<slug>-p<N>` fits Herdr's 32-char limit). Include `Mode: <mode>` and `Model: <model> (<thinking>)` at the top, followed by:
   - **Goal**: one paragraph.
   - **Context**: exact files, symbols, and the relevant `AGENTS.md`/skills the implementer must read.
   - **Steps**: numbered, concrete, file-level.
   - **Acceptance criteria**: numbered, each one checkable by reading the diff or running a command.
   - **Verification**: exact commands to run (from the repo's guides / `package.json`).
   - **Out of scope / constraints**: what not to touch. Default: do not commit, push, or open PRs; do not edit `AGENTS.md`; do not weaken checks or update baselines.
4. Default: one phase. Each extra phase costs a fresh sub-agent that re-reads everything, plus your full verify and a handoff, so split only when the task will not fit one sub-agent's context. Then put each part under `## Phase 1`, `## Phase 2`, … (or `## Phase N: title`), numbered from 1 in order, each with its own steps and acceptance criteria.
5. Show the user a short summary, the chosen `model` (`thinking`), `mode`, the phase count, plus the plan path. **Stop and wait for approval.** Apply requested edits to the plan file before continuing.

## 2. Phase loop

```bash
"$HOME/.pi/agent/skills/subagent/scripts/subagent.sh" phases <slug>        # prints phases=1 2 ... (a plan without phase headings: phases=1)
```

For each phase `N` in order, run steps 3–6 with a **fresh sub-agent** `sub-<slug>-p<N>`; the previous one is closed first. State between phases lives only in the plan file and the working tree.

## 3. Spawn

```bash
"$HOME/.pi/agent/skills/subagent/scripts/subagent.sh" spawn <slug> <N> "<model>" "<thinking>"
```

- Refuses if the plan or phase does not exist, if another `sub-<slug>-p*` is still running, or (N > 1) if the plan has no `## Phase <N-1> handoff` section.
- Splits the caller's pane right or down by its geometry, without taking focus, starts `pi --exclude-tools ask_user_question` there, and waits until it is ready. On any startup error it closes the new pane.
- Exit 0 prints `agent=sub-<slug>-p<N>`, `backend=`, `handle=`, `pane=`, and more; the script records them. Every later command takes the `agent` name.
- Non-zero: show the error and stop.
- Do not edit files in this worktree while the sub-agent is working.

## 4. Delegate

Run with a `bash` tool `timeout` of `3700` seconds (the same for every `delegate`, `answer`, `fix`, and `prompt` below):

```bash
"$HOME/.pi/agent/skills/subagent/scripts/subagent.sh" delegate sub-<slug>-p<N>
```

It sends the fixed execute prompt: the whole plan, or only `## Phase N` plus the handoff notes for a phased plan. The sub-agent reports DONE / NOT DONE, files changed, each criterion pass/fail, checks run, skips, and asks via `QUESTION:` lines. The script waits up to 3600 s for the turn and reads the sub-agent's verbatim last assistant message from its session `.jsonl`, falling back to the screen.

Route the result:
- **Exit 2** (`status=blocked` or a `QUESTION:` line): go to **4a**.
- **Exit 0**: if the report is not a clear DONE / NOT DONE, or it ends by asking something without the `QUESTION:` prefix, go to **4a**. Otherwise go to **5**.
- **Exit 1** (`stop_reason=error|aborted`, `status=error|exited`, or Herdr failure): read the output. If it says the agent is still working, follow its wait instruction, then `"$HOME/.pi/agent/skills/subagent/scripts/subagent.sh" read sub-<slug>-p<N>`. Never re-send blindly. If the sub-agent hit a transient error, you may resume once with `"$HOME/.pi/agent/skills/subagent/scripts/subagent.sh" prompt sub-<slug>-p<N> "Resume where you stopped and finish with the same report."`; otherwise report and stop.

### 4a. Sub-agent questions

**Normal mode:** if the plan already answers it, answer from the plan. Otherwise ask the user (one `ask_user_question` call) and relay their answer.

**YOLO mode:** do not ask the user. Pick the most sensible answer, in this order of authority: the plan, the repo's `AGENTS.md` and guides, existing patterns in the code, then the smallest option that stays in scope. Escalate to the user (one `ask_user_question` call) only when the question involves:

- committing, pushing, opening or updating a PR;
- deleting data, or deleting files the plan does not name;
- a remote or production database or service;
- secrets or credentials;
- going beyond the plan's scope.

In YOLO mode, append each answer to `plans/<slug>.md` under `## Decisions (YOLO)`: the question, your answer, and a one-line reason.

**Reply in both modes:**

```bash
"$HOME/.pi/agent/skills/subagent/scripts/subagent.sh" answer sub-<slug>-p<N> "<answers>"
```

For a `blocked` TUI dialog, answer with `herdr agent send-keys sub-<slug>-p<N> ...` (app: `hc keys <handle> ...`), then `herdr agent wait sub-<slug>-p<N> --timeout 3600000` (app: `hc wait <handle> --timeout 3600`) and `"$HOME/.pi/agent/skills/subagent/scripts/subagent.sh" read sub-<slug>-p<N>`. Route the result as in step 4.

## 5. Verify (independently)

1. Treat the sub-agent's report as claims, not evidence (re-read anytime with `"$HOME/.pi/agent/skills/subagent/scripts/subagent.sh" read sub-<slug>-p<N>`).
2. `git status --short` and `git diff` (include untracked files). Review every changed file against the plan (for a phased plan: this phase and the phases before it).
3. Check each acceptance criterion of this phase yourself. Run the plan's Verification commands yourself and follow the repo's verification rules (watchers, lint, named test suites).
4. Hunt for: skipped steps, work from later phases, scope creep, unrelated files touched, untouched sibling callers, new `any`, stubs/TODOs, disabled or weakened tests/checks, baseline edits, commits or pushes it was told not to make.

## 6. Decide

**Gaps found** (fix round R, R <= 3, same sub-agent):

1. Append the fix section to `plans/<slug>.md`: `## Fix round R` (plan without phases) or `## Phase N fix round R` (phased plan). List numbered gaps, each with `file:line`, what is wrong, expected result, and how you will check it.
2. Send it (the script refuses if the section is missing or R > 3):
   ```bash
   "$HOME/.pi/agent/skills/subagent/scripts/subagent.sh" fix sub-<slug>-p<N> <R>
   ```
3. Route the result as in step 4 (questions go through 4a), then return to step 5.

**Still failing after round 3:** stop. Leave the pane open and run no later phases. Tell the user the remaining gaps, the agent name (`sub-<slug>-p<N>`), and the `pane` from spawn.

**All criteria of this phase pass and checks are green:**

```bash
"$HOME/.pi/agent/skills/subagent/scripts/subagent.sh" close sub-<slug>-p<N>
```

- More phases left: append `## Phase N handoff` to `plans/<slug>.md`, covering what changed (files), decisions made, and anything the next phase must know. Write facts you verified, not the sub-agent's claims. Then go back to step 3 with `N+1`.
- Last phase: report to the user: what changed, checks run with outcomes, anything unverified, and (YOLO) the decisions you made on their behalf.

## Rules

- Never close panes or terminals you did not create. `"$HOME/.pi/agent/skills/subagent/scripts/subagent.sh" close` only accepts agents it spawned and refuses the caller's pane or terminal.
- Never commit, push, or open PRs unless the user explicitly asked in this conversation.
- The plan file is the single source of truth. Every instruction, answer rationale, fix round, and handoff goes in it, not only in a prompt.
