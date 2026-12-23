# Slice brief — the prompt you hand a builder agent

```
You are implementing slice <S1> of docs/design/<feature>.md.

Read first: docs/design/<feature>.md, AGENTS.md, docs/FEATURE_MAP.md.
Build only the files in the file map for this slice. Do not add, rename, or move files.
Do not change types or signatures without asking.
No new dependencies.

When done, run the `verify-change` skill and reply with:
1. Files changed (one line each).
2. Evidence table: acceptance criterion → command or app step → actual output → pass/fail.
3. Anything you could not verify, and why.
4. Anything that surprised you or contradicts the design.

STOP and ask if: you need a new file outside the map, a contract change, >10 files,
the design contradicts the code, or the same fix fails twice.
```
