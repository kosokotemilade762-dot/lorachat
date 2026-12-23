---
name: verify-change
description: "Use before claiming any change is done — run the real checks, drive the app via the feature map, and report an evidence table."
---

# Verify change — no evidence, no "done"

## When to use

Before reporting any change as complete, and before opening a PR. Also before answering
"does X work?" / "why is X broken?" about the running app.

Why: a verification loop is what lets an agent write *correct* code without a human running
the app for it. Reading code is not verification.

## Workflow

1. **Static gate.** Run the project's checks and read the output (do not assume):
   - `bash tools/factory/factory_check.sh` (boundaries, PR size/mutation when a base ref is set)
   - the project's own analyzer / compiler / linter for the touched layer (see `AGENTS.md`)
2. **Targeted tests.** Run the tests that cover the changed area first, then the full suite.
   New behaviour needs a new test. A bug fix needs a test that failed before the fix (see
   `mutation_check.py`).
3. **Run the real app** for anything user-visible. Open `docs/FEATURE_MAP.md`, use the boot
   command and the row for this feature to reach it. Record each step you took and what you
   saw (text, state, screenshot). Never invent a widget key — if the map is wrong or has no
   row, fix the map in the same change.
4. **Check every acceptance criterion** from `docs/design/<feature>.md` (or
   `docs/PLAN.md`) one by one.
5. **Report a table** in your reply:

   | Criterion | How checked | Actual result | Pass/Fail |
   |---|---|---|---|
   | A1: ... | `<test command>` / steps | `All tests passed` / saw X | PASS |

6. **State what you could not verify** — hardware, radio, phone-only behaviour, permissions —
   plainly and mark it NOT VERIFIED. The human will do those tests.

## Rules

- No claim without a command or an observed step; quote actual output, not a summary of it.
- If a check cannot run in this environment, say so and why — do not substitute reasoning
  for evidence.
- Never delete, skip, comment out, or loosen a test or check to get green. Fix the cause; if
  the test is genuinely wrong, say so and explain before changing it.
- If the feature is unreachable in the running app, that is a finding, not a blocker to hide.
- A passing suite of tests that would pass without your change is not evidence — run the
  mutation check.
