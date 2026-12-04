# Optional jev check

Run this after `check` passes, and only when pi's `codemode` tool is available. Other agents skip it.

jev is a classifier. It answers typed questions about each changelog entry and the draft as a whole. It is advisory, never an editor:

- **Category disagreement:** jev's top category differs from the draft's with probability at least 0.7. Re-decide the entry using the [kind table](../../commit/SKILL.md#kinds), or keep it and be ready to say why.
- **User-facing mismatch:** a non-Internal entry with user-facing probability below 0.3, or an Internal entry above 0.7. Recheck the category.
- **Missed breaking change:** breaking probability of at least 0.7 on an entry the draft does not mark breaking. Confirm against the diff.
- **Low scores:** specificity or evidence match below 2 of 3. Rewrite vague entries and look for missed work.

Privacy: the script sends only entry text, the title, `why`, commit subjects, and changed file paths. It never sends diff hunks, so report data and PII stay local.

Set `dir` to the branch's `tmp/pr-metadata/<branch>` directory, then run it with `codemode`:

```js
// @options: {"timeout_ms": 120000}
const dir = "tmp/pr-metadata/<branch>";
const sh = async (command) => {
  const r = await tools.bash({ command, timeout: 30 });
  if (r.exit_code !== 0) throw new Error(r.output);
  return JSON.parse(r.output);
};
const draft = await sh(
  `jq -c '{title, why, entries: [.entries[] | {category, scope, text, breaking: (.breaking // false)}]}' ${dir}/draft.json`
);
const evidence = await sh(
  `jq -c '{subjects: [.commits[].subject], paths: [.files.core[:40][].path]}' ${dir}/evidence.json`
);

const available = await models.getAvailableOfType("classifier");
const jev = [
  "typesafe/jev-latest",
  "openrouter/typesafe/jev-1.13",
  "openrouter/~typesafe/jev-latest",
]
  .map((key) => available.find((m) => `${m.provider}/${m.id}` === key))
  .find(Boolean);
if (!jev) return "jev unavailable; skip this optional check";

const categories = {
  Features: "Users can do something they could not do before",
  Improvements: "Released behavior worked and is now clearer, easier or safer",
  Fixes: "Released behavior was wrong and is now right",
  Performance: "Same behavior, measurably faster or smaller",
  Security: "Closes a vulnerability or tightens access",
  Internal: "No user-visible change: refactors, tests, CI, tooling, docs",
};
const perEntry = await Promise.all(
  draft.entries.map((entry) =>
    models.classify(jev, {
      state: {
        entry,
        pr: { title: draft.title, why: draft.why },
        commitSubjects: evidence.subjects,
      },
      questions: {
        category: {
          type: "choice",
          instructions: "Which changelog category fits this entry best?",
          criteria: categories,
        },
        userFacing: {
          type: "bool",
          instructions: "Would a user of the product notice this change?",
          criteria: {
            true: "Visible in the product or its behavior",
            false: "Only developers or operators notice",
          },
        },
        breaking: {
          type: "bool",
          instructions:
            "Does this entry break existing users, integrations or data without action?",
          criteria: { true: "Requires action or breaks compatibility", false: "Compatible" },
        },
      },
    })
  )
);
const overall = await models.classify(jev, {
  state: { draft, commitSubjects: evidence.subjects, changedPaths: evidence.paths },
  questions: {
    specificity: {
      type: "score",
      instructions: "How specific and concrete are the entries and why?",
      criteria: ["vague", "generic", "mostly concrete", "concrete outcomes a user recognizes"],
    },
    evidenceMatch: {
      type: "score",
      instructions: "How well do the entries match the commit subjects and changed paths?",
      criteria: ["contradicts", "misses major work", "minor gaps", "matches"],
    },
  },
});

const flags = [];
const rows = perEntry.map((r, i) => {
  const e = draft.entries[i];
  if (r.stopReason !== "stop") return { entry: e.text, error: r.errorMessage };
  const a = r.answers;
  const top = a.category.probabilities[a.category.choice];
  if (a.category.choice !== e.category && top >= 0.7)
    flags.push(`"${e.text}": draft ${e.category}, jev ${a.category.choice} (${top.toFixed(2)})`);
  if (e.category !== "Internal" && a.userFacing.probability < 0.3)
    flags.push(
      `"${e.text}": jev thinks it is not user-facing (${a.userFacing.probability.toFixed(2)})`
    );
  if (e.category === "Internal" && a.userFacing.probability > 0.7)
    flags.push(
      `"${e.text}": Internal but jev thinks users notice (${a.userFacing.probability.toFixed(2)})`
    );
  if (!e.breaking && a.breaking.probability >= 0.7)
    flags.push(`"${e.text}": jev thinks it is breaking (${a.breaking.probability.toFixed(2)})`);
  return {
    entry: e.text,
    draft: e.category,
    jev: a.category.choice,
    p: +top.toFixed(2),
    userFacing: +a.userFacing.probability.toFixed(2),
    breaking: +a.breaking.probability.toFixed(2),
  };
});
if (overall.stopReason === "stop") {
  if (overall.answers.specificity.score < 2)
    flags.push(`specificity ${overall.answers.specificity.score.toFixed(1)}/3`);
  if (overall.answers.evidenceMatch.score < 2)
    flags.push(`evidence match ${overall.answers.evidenceMatch.score.toFixed(1)}/3`);
}
return {
  model: `${jev.provider}/${jev.id}`,
  rows,
  scores:
    overall.stopReason === "stop"
      ? {
          specificity: +overall.answers.specificity.score.toFixed(2),
          evidenceMatch: +overall.answers.evidenceMatch.score.toFixed(2),
        }
      : overall.errorMessage,
  flags,
};
```

An empty `flags` list means jev agrees with the draft. If the script returns "jev unavailable", skip this step and say so in the handoff.
