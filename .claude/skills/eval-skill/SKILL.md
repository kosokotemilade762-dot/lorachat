---
name: eval-skill
description: "Use when creating or editing a skill, rule, or AGENTS.md line — prove it changes agent behaviour before keeping it."
---

# Eval a skill — a unit test for your instructions

## When to use

Whenever a skill, a rule, an AGENTS.md line, or a feature map changes — and again when you
change the model. Skills cost tokens in every conversation and can be silently ignored;
an unevaluated rule is a hope, not a guarantee.

## Workflow

1. **Write a rubric** — 3 to 7 yes/no, observable criteria taken from the failure you are
   fixing. Bad: "writes good code". Good: "opened the cited file before naming a cause".
2. **Write 3+ scenarios** that trigger the skill: short, realistic prompts with a repo state
   that exposes the failure. Store them under `docs/evals/<skill>/<n>/` with neutral names —
   the agent must not know it is being tested (it changes behaviour if it does).
3. **Run both arms.** For each scenario, run once *without* the skill/rule and once *with* it,
   each in a fresh session and separate directory. Same model. Record whether each rubric
   item was met.
4. **Judge separately.** Score with a deterministic check where possible; otherwise a
   different model than the one under test, given only the rubric and the transcript/output,
   forced to answer yes/no per criterion. Never let the acting model grade itself.
5. **Decide.** Keep only if the with-skill score is clearly higher and nothing regressed.
   If it is the same without the skill → delete it. If worse → rewrite the rubric trigger
   (usually the description is too vague) and re-run. Repeat until the rubric is
   consistently met (e.g. 10/10 across models you use).
6. **Log** the result in `docs/EVALS.md`, with model names and date.

## Rules

- Test the behaviour, not the phrasing ("did it open the file", not "did it say it opened").
- One change per eval run; otherwise you cannot tell what helped.
- Re-run after any model upgrade — a rule that mattered last model may be built in now.
- Prefer making the check deterministic (lint/CI) over a skill; if you can move it up the
  enforcement ladder, do that instead of eval-ing a prompt.
