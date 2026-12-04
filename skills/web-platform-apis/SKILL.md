---
name: web-platform-apis
description: >-
  Look up current, Baseline-compatible web platform APIs, browser performance
  (INP, long tasks, content-visibility), browser security/privacy, and form
  autofill/IME/accessibility patterns via the modern-web-guidance CLI. Use when
  writing or auditing client-side browser APIs, performance optimizations,
  security/privacy controls, or native form/IME behavior — not for
  component-library UI primitives, styling, or backend/infra work.
---

<!-- Upstream CLI & reference skill: https://github.com/GoogleChrome/modern-web-guidance/blob/main/skills/modern-web-guidance/SKILL.md -->

# Web Platform APIs

Query Google Chrome's live `modern-web-guidance` catalog for modern browser APIs and Baseline compatibility data instead of guessing from training weights.

## Scope

- **Use for:** Web/JS platform APIs (`AbortSignal`, `Intl`, `Temporal`, `structuredClone`, streams, URL, Web Crypto, Clipboard, observers), client-side performance (INP, long tasks, `content-visibility`, fetch priority), browser security/privacy (CSP, Trusted Types, HTML sanitization, passkeys, origin checks), and native form/input behavior (`autocomplete`, IME composition safety, error announcements).
- **Skip for:** UI components, dialogs, popovers, tables, or styling owned by the project's component library or design system; backend, database, CI/infra, and test tooling tasks.

## Workflow

1. Search with a short, generic 2–5 word capability query (omit framework and app/domain names):
   ```bash
   npx -y modern-web-guidance search "<query>"
   ```
2. Retrieve the matching guide ID(s) (comma-separated when multiple apply):
   ```bash
   npx -y modern-web-guidance retrieve "<id>"
   ```
   If large output is written to a temp file, read that file with the file-reading tool.
3. For periodic codebase audits (~20% of the catalog has deterministic rules):
   ```bash
   npx -y modern-web-guidance legacy-scan <path> --json
   ```
   Verify every finding against its `keepWhen` / `dropWhen` rubric and the project's runtime floor before editing.
4. If a subcommand or flag changes upstream, run `npx -y modern-web-guidance --help` and follow its current usage.

## Applying Guides

- Follow the project's own rules and runtime targets first; adapt vanilla guide snippets rather than overriding project conventions, types, or browser/JS targets.
- Default to **Baseline Widely Available** — include the guide's fallback for newer features unless the project specifies a higher browser floor.
