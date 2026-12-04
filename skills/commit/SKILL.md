---
name: commit
description: Write a standard commit message with a typed Changes list that PR metadata and the changelog are built from. Use whenever you create or reword a commit in this repository, or when commitlint rejects a message with body-changes.
---

# Write a commit

This skill grants no permission to commit, push, or open a PR. Follow the repository's authorization rules.

## Shape each commit

- One outcome per commit. Keep tests with the code they protect. Do not bundle unrelated fixes.
- Stage only the files for that outcome. Never include report payloads, PII, credentials, signed URLs, or review tokens in a message.

## Message format

```text
<type>(<scope>)!: <outcome in plain words>

<1–3 lines: the problem and what is now possible, in users' words.>

Changes:
- <kind>: <one outcome>
- <kind>: <long outcome that wraps
  onto an indented continuation line>

Notes:
- <migration, deploy order, new env var, deliberate omission, or found-not-fixed>

Refs: COM-123
BREAKING CHANGE: <what breaks and what to do>
```

- `Changes:` is required for `feat`, `fix`, and `perf`. commitlint's `body-changes` rule blocks the commit without it. It is welcome on every other type.
- End each section with a blank line. Body lines stay within 100 characters.
- `Notes:` is optional. Each note must be acted on or mentioned in the PR, so omit routine details.
- Add `Refs:` or `Closes:` only for links you were given. Never derive them from branch names.
- Add `!` and a `BREAKING CHANGE:` footer only for a real breaking change.

## Kinds

Classify each bullet using the first row that matches.

| Kind          | Changelog category | Use when                                                     |
| ------------- | ------------------ | ------------------------------------------------------------ |
| `security`    | Security           | It closes a vulnerability or tightens access                 |
| `feature`     | Features           | Users can do something they could not do before              |
| `fix`         | Fixes              | Released behavior was wrong and is now right                 |
| `improvement` | Improvements       | Released behavior worked and is now clearer, easier or safer |
| `perf`        | Performance        | Same behavior, measurably faster or smaller                  |
| `internal`    | Internal           | No user-visible change: refactors, tests, CI, tooling, docs  |

A fix to something introduced earlier in the same unmerged branch is `internal`, not `fix`. Name the commit it corrects, for example `- internal: Keep cleared rates empty (corrects 3f2a1c9)`. It never reaches the changelog.

## Header type

Derive the header type from the kinds:

- Any `feature` → `feat`
- Otherwise any `fix`, `improvement`, or `security` → `fix`
- Otherwise `perf` → `perf`
- Otherwise `refactor`, `test`, `ci`, `docs`, `chore`, or `style`

commitlint rejects a header below the derived type, such as `fix` with a `feature` bullet. Scopes come from `commitlint.config.js` and describe maintained areas, not ticket IDs.

## Examples

```text
feat(submission-history): run large PDF exports as a background job

Exports estimated above ~15s in the browser now run on the server, with a corner panel for
progress, cancel and download.

Changes:
- feature: Large PDF exports run in the background and notify when ready
- improvement: The export dialog says up front when an export will run in the background
- internal: Add report-exports and report-export-background functions

Notes:
- Apply 20261013120000_create_report_export_jobs.sql before deploying

Refs: COM-63
```

```text
fix(eftr): keep an exchange rate the user cleared empty

Changes:
- internal: Stop the rate refresh refilling a cleared field (corrects 8b41d0e)
```

Merge, `fixup!`, `squash!`, and `revert` commits are exempt.
