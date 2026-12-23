# Skill evals — log

<!-- An eval is a unit test for a skill / rule / AGENTS.md line. Run it whenever one changes,
     and re-run when you change the model. Delete a skill that scores the same with and
     without it. -->

## Eval: <skill or rule name> — <date>
- Change being tested: <diff summary>
- Model(s): <model A>, <model B>
- Rubric (yes/no, observable): <e.g. "reads the cited file before claiming a cause">
- Scenarios (neutral folder names; the agent is not told it's being tested):
  1. <scenario file / prompt>
  2. <scenario file / prompt>
  3. <scenario file / prompt>
- Results:

| Scenario | Without | With | Notes |
|---|---|---|---|
| 1 | <0/1 or score> | <0/1 or score> | |
| 2 | | | |
| 3 | | | |

- Judge: <different model / deterministic check> · Score with: <avg>
- Verdict: keep | change | delete · Next re-run: <when>
