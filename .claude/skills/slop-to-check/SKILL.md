---
name: slop-to-check
description: "Use when an agent repeats a mistake or ignores a written rule, or when CLAUDE.md or AGENTS.md is too long. Turns rules into automatic checks."
---

# Turn a recurring agent mistake into a check

## When to Use

Use when the user complains that their coding agent keeps doing the same wrong thing — "it always writes X", "AI did Y again", "how do I stop my agent from doing Z" — or says a rule they added to the agent's instructions keeps being ignored. They want the mistake stopped for good.

**If the rules file itself is the problem** (too long, ignored, contradictory), follow `references/shorten-rules-file.md` instead of the steps below.

Skip it for one-off slips (just fix them) and for gaps where the agent was never told the requirement (add it to the brief instead).

The user may not read code fluently. **They describe what went wrong in plain words; you do the engineering.** Never ask them to pick a lint rule, name a library, or choose a config format. Ask about behaviour, then decide the machinery yourself.

## The one idea

An agent will ignore a sentence in a rules file. It cannot ignore a check that fails.

Every correction should become something that runs by itself. A line in `AGENTS.md` is a wish; a check that fails the build is a guarantee. Aim for the check, fall back to prose only when nothing can be checked.

Before writing a check, ask whether a small refactor or a stricter type would make the mistake impossible. If so, do that instead: it is cheaper than any check.

## When NOT to use

- A one-off typo or a single bad answer — just fix it.
- The agent was missing information (it couldn't know the requirement) — add the requirement to the brief, not a check.
- A problem that only exists in prose ("be more careful") — ask the user for a concrete example first.

## Workflow

### 1. Get the evidence — at most 3 plain questions

Ask only what you need:

1. "What did the agent write or do that was wrong? Paste it if you have it."
2. "What should it have done instead — in your own words?"
3. "Is this one project, and has it happened more than once?"

Use the user's last real example if they have one; otherwise find a matching example in the repo yourself. Do not ask them to judge whether a rule is feasible, how often, or which tool.

### 2. Classify the mistake, pick the check

| What went wrong | The check to build |
|---|---|
| **Forbidden move** — imported the wrong layer, used `useEffect` / raw `setTimeout` / raw SQL / direct HTTP / eval | Lint rule or dependency-boundary rule that fails before code is accepted |
| **Wrong value or shape** — wrong date, mangled ID, wrong total, dropped field | Test on the real failing example, or a schema/validator that rejects it |
| **Missing guard** — no auth check, no CSRF token, no timeout, no rate limit | A test that performs the bad action and asserts the safe response (401/403/400) |
| **Something broke later** — overwritten, duplicated, lost on rerun | Regression test replaying the exact sequence twice and asserting the invariant |
| **A rule in prose was ignored** | Rewrite that prose line as one of the rows above, then delete the line |
| **Only visible when running** (jank, flicker, wrong screen, broken flow) | Runtime check: a script that drives the app and asserts the outcome (screenshot, DOM state, console), not a lint rule |
| **Your call was arbitrary** (date order, rounding, how to display ambiguity) | Get the user's decision once, write it into a test with the real ambiguous sample |

If several rows fit, pick the one that needs the least new machinery. If none fit, say so plainly and propose the closest thing rather than inventing a framework.

### 3. Find the project's existing tools — you do this, silently

Run `python3 scripts/detect_stack.py <project-dir>` (inside this skill) to see what the project already uses: language, linter, test runner, scripts. Read the lint config and test setup before writing anything.

Order of preference:
0. If the repo has `tools/factory/boundaries.config`, one line there. It covers forbidden imports, text and dependencies in any language.
1. A rule in the project's **existing linter** (ESLint, Ruff, Biome, golangci-lint, RuboCop…).
2. A test file in the project's **existing test runner** (Vitest/Jest, pytest, go test…).
3. A tiny standalone **script** plus one line in the existing `package.json` / `pyproject.toml` / `Makefile`, using only what is installed.
4. Only if there is no tooling at all: one small self-contained check script, and tell the user plainly what running it means.

Never add a new framework for one check. One check per mistake — do not bundle.

### 4. Write the message so it teaches

Every check's failure message needs three things:

1. **what** is wrong,
2. **why** it matters (one line),
3. **what to do instead** — the sanctioned alternative.

Bad: `Forbidden import.`
Good: `The page code can't import from the backstage code — it makes the app lag. Use bridge.ts instead.`

Ship the alternative with the ban. If there is no sanctioned way to do the right thing, build the helper first — otherwise the agent invents a workaround.

### 5. Prove it — do not skip

1. Run the check against the **bad example**. It must fail. Show the user the exact failure message.
2. Run it against the current code. It must pass — or reveal the old copies, which is the next step.
3. Only then say it is switched on.

A check that has never failed on the bad example is decoration. If you cannot reproduce the failure, say so and keep working.

### 6. Clean up the old copies, or report exactly what is left

Block new occurrences, then count existing ones. Fix them in the same session when small; if you leave some, tell the user where and why. Old copies are what the next agent will copy as "the established pattern".

### 7. Report in plain words — short

Keep the reply under roughly 120 words and skip tool names. Use this shape:

```
Built: <what the automatic check is, in one plain sentence>.
What happens now: when the agent does <mistake>, the <build/save/test> stops with:
  "<the actual message>"
Proof: I ran it on the bad example — it stopped it. On your current code it passes.
Old copies: fixed N / found N and left because <reason>.
Next (optional): <one step>.
```

Translate jargon on first use — "the build (the step that checks the app before it's accepted)", "lint rule (an automatic check that runs on your code)". If the user's level is unknown, assume no code fluency.

## Guardrails

- The answer is never "I added a rule to AGENTS.md." Prose is the fallback, not the fix.
- A ban without an alternative creates a workaround; an error that only says "forbidden" sends the agent hunting for a loophole.
- If the user's correct behaviour is debatable (e.g. how to read 03/11/2026), ask them once, then encode their decision.
- Check behaviour, not implementation details — the check should survive a rename or refactor of the good path.
- Keep the check small and ownable: put one line in the check file saying why it exists and when it can be retired (checks encode today's understanding; they can outlive it).
- Never claim it works without the fail-then-pass run from step 5.

## Files

- `references/check-recipes.md` — copy-paste starting points per problem type (linters, tests, boundaries, runtime checks).
- `references/shorten-rules-file.md` — sort every rule in a long CLAUDE.md or AGENTS.md: check, docs, keep or delete.
- `scripts/detect_stack.py` — prints the project's language, linter, test runner, and scripts so you know what to extend.
