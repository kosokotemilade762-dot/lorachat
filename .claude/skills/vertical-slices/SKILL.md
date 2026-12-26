---
name: vertical-slices
description: "Use to implement an approved design as thin end-to-end slices, one per PR, verified before the next."
---

# Vertical slices — tracer bullets, not horizontal layers

## When to use

Implementing an approved `docs/design/<feature>.md`. Also when an agent proposes a plan
that does "all the database, then all the services, then all the UI, then all the tests".

Why: agents default to horizontal work — every layer finished in turn means nothing can be
tested until the end, when the change is big and re-steering is expensive. A vertical slice
is the thinnest path through every layer, runnable and checkable at each step.

## Workflow

To hand a slice to another agent, use `docs/factory/SLICE_BRIEF.md` as the prompt.

1. **Read the design doc.** If it has no slice list, add one before coding:
   - **S1 — walking skeleton:** the thin real path end-to-end with stubs where logic is not
     ready (a stub screen + stub store + real frame encode, or whatever crosses all layers).
     It must run and be observable.
   - **S2 — real data path:** replace the stubs with the real implementation.
   - **S3 — rules and edge cases:** validation, errors, retries, limits.
   - **S4 — polish:** UI details, copy, performance — only if the design asks for it.
2. **Announce the slice** in one or two lines: what it includes, what stays stubbed, and the
   exact check that proves it works.
3. **Implement only that slice.** Do not touch files mapped to later slices.
4. **Run `verify-change`** for the slice. Show the evidence table.
5. **One slice = one small PR** (aim for at most 400 changed lines and 10 files; CI fails above 800 lines or 20 files).
   Update the checkbox in the design doc. Stop and report. Start the next slice only after
   the human has seen the evidence (or explicitly delegated reviewing it).
6. **Re-steer early.** If S1 shows the design is wrong, fix the design doc now — before S2.
   Cheap now, expensive later.

## Rules

- Never write a layer completely before the layer above it can call it.
- Every slice ends with a working, testable artifact — no slice is "just refactoring until
  the next one".
- A new layer/file outside the file map → stop and update the design first.
- Do not add tests for future slices; each slice brings the tests for its own criteria.
- If the same fix fails twice, stop and report what was learned. Then use `review-change` to decide
  whether to keep the slice or scrap it.
