@AGENTS.md

# Working with the owner

1. Work one phase at a time, in the order in `docs/PLAN.md` §10, starting with a task list.
2. At the end of each phase: CI green, commit, update `docs/STATUS.md`, then STOP and give the owner:
   - (a) what was built,
   - (b) exact hardware and phone test steps,
   - (c) what "pass" looks like.

   Wait for their results before starting the next phase.
3. Decisions the plan doesn't cover:
   - cheap to change later: pick the sensible option and log it in `docs/DECISIONS.md`;
   - expensive to change later: ask the owner first.
4. The owner is a beginner at app development but comfortable with ESP32 and hardware. Be direct and
   concise, and explain any new tool or concept in 1 or 2 sentences.
5. The owner can't run Flutter or arduino-cli locally. Everything they install comes from GitHub Actions.
