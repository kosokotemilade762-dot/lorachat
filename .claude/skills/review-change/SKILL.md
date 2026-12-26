---
name: review-change
description: "Use to judge an agent's work, mid-run or before accepting it: keep, shrink, send back or scrap. Also when a result isn't what was asked for."
---

# Review a change

## When to use

- An agent has been running for a while and the user wants to know whether to continue.
- The result arrived and "this doesn't look like what I asked for".
- "Is this good to merge?", or a change too big to read whose tests pass but nobody trusts.

`verify-change` is the builder proving its own work. This skill is the second look, so run it in a
fresh session. The user may not read code fluently: do the reading and give a short, plain verdict.

## Before the run

Keep agent work on its own branch, worktree or copy, so scrapping it costs one command.
Take the first look at the first result, or after about an hour. Don't wait for the whole run.

## Look in this order, cheapest first

1. **Shape.** Compare with `docs/design/<feature>.md`: files outside the file map, renamed folders,
   changed signatures, crossed boundaries, stubs still empty. With no design doc, compare with the
   request.
2. **Size.** Over about 400 changed lines or 10 files, ask for the smallest version that meets the
   request before reading further. "Write less code" is a valid finding.
3. **Hotspots.** Rank changed files by size and nesting. Read the top three, plus anything touching
   money, login, files, radio or the network.
4. **Side effects.** New timers, new network calls, new dependencies, disabled tests or lint rules.
5. **Evidence.** Is there a `verify-change` table with real output? Do the tests assert what the user
   asked for, or only what the code happens to do?
6. **Break the tests on purpose**, for core logic only, on a scratch copy. Make one small break at a
   time: flip a comparison, shift a boundary by one, remove a check. Run the tests after each. Stop
   after about 10 breaks or 10 minutes. Every break the tests miss is a weak test.

Match the effort to the change. A 20-line change needs steps 1 to 5 at a glance.

## Verdict

Mid-run:
- **Keep going**: the shape matches. Say when to look next.
- **Scrap**: the shape is not what was agreed.

Before accepting:
- **Merge**, **merge with small fixes**, or **send back**, with at most five concrete items and a
  reason for each.
- **Scrap** if fixing it costs more than a clean start.

Always say what you did not look at.

## Scrapping

1. If the shape is right and one corner is off, fix the corner. Don't scrap.
2. Write 3 to 5 lines in `docs/HANDOFF.md` under "Dead ends": what didn't match, the likely cause
   (vague request, missing design, two ideas in conflict), and what changes next time.
3. Tell the user what will be lost, then delete the branch or copy. Never revert the user's main
   branch without asking.
4. Fix the cause first: tighten the design, split the slice, or add a check with `slop-to-check`.
5. Retry in a fresh session. After three scrapped attempts at the same job, stop and make it smaller.

## Rules

- "Tests pass" is where the review starts, not the verdict.
- Never print a secret found in the diff. Name the file and line.
- If the user can't follow what a change does after a plain explanation, that is a finding.
