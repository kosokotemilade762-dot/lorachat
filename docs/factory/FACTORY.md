# The Software Factory — doctrine

Distilled from four talks:

| # | Source | Core message in one line |
|---|---|---|
| 1 | Dex Horthy (HumanLayer) on David Ondrej's podcast | Program design before code; vertical slices; context engineering; the lights-off factory fails |
| 2 | Lauren (Cursor) — "the trust curve" talk | Verification is the #1 skill; feature maps; evals for skills; hard CI constraints beat prose |
| 3 | Lauren + Matt stream — "software factory" | A factory is a trigger + a loop; don't automate a bad loop; the Poteto pyramid v2 |
| 4 | IBM Technology — BMAD vs GSD | Spec-driven development vs context rot; fresh subagents; the method must fit the problem |

---

## A. What a factory is

**A factory is a trigger plus a loop.** Nothing more, nothing mysterious, nothing to buy.

```
trigger (schedule | CI fail | crash | user report | PR event)
  → loop: read context → plan → build one slice → verify → gate → merge
```

**Rule 0 — don't automate a bad loop.** The low-trust loop is: agent writes mediocre code →
human runs the app and reviews everything → human prompts again. Automating that just makes
crap PRs arrive faster. Fix quality first, throughput second — like a t-shirt factory that
must make a wearable shirt before you worry about shirts per hour.

The factory serves the product. It is a byproduct of improving the thing you ship, never the
product itself. If you have no users yet, do things that don't scale; the factory is a
distraction until feedback volume is your bottleneck.

---

## B. The enforcement ladder — move every rule as high as it can go

Higher = deterministic, costs **no tokens**, cannot be forgotten by the agent, cannot be
skipped by a human either. This ladder is the "Poteto pyramid v2": the bottom layers are the
expensive, soft ones (rules, skills, human review); move work **up**.

| # | Layer | Cost | Can the agent forget it? | Example |
|---|---|---|---|---|
| 1 | **Codebase design** | 0 | No — the right way is the shortest path | Feature lives in one folder; footgun API refactored away |
| 2 | **Types / compiler** | 0 | No | `strict-casts`, no `dynamic`; Rust-style compiler |
| 3 | **Static analysis / lint / import boundaries** | 0 | No | Ban `useEffect`; no HTTP outside the map download; `mesh_core` may not include Arduino |
| 4 | **CI gates + tests** | ~0 | No | Golden vectors, simulator gates, mutation check, offline check, PR size cap |
| 5 | **Machine verification skill** | low | Rarely | Agent boots the app, reaches the feature via the feature map, checks it |
| 6 | **Skills + AGENTS.md rules** | tokens every session | Yes | "Read before you edit"; "one slice per PR" |
| 7 | **LLM judge + human review** | highest | n/a | Second model reviews; you review on main |

Consequences:

- Every time you correct the same thing twice, move the rule up one layer (see §F).
- If you only have layer 6–7, the codebase will slowly turn to trash. Prose is a wish; a
  failing check is a guarantee.
- The rules file has the same cost, so `check_rules_file.py` caps its length. To shorten one, use
  `slop-to-check`.
- Skills make conversations start "10% full" because every description is injected. Delete
  what earns nothing. Prefer a script/generator over a skill ("generate the file consistently")
  because the script costs zero inference.

---

## C. The gates before code

Decisions are cheapest early, and an agent is sharpest early in its context window. So the order is
always: **product → architecture → program design → vertical slices**.

- The first three live in one file, `docs/DESIGN_TEMPLATE.md`, and the `plan-before-code` skill fills
  it in with the user. Program design (file map, signatures, call path, tests, uncertain choices) is
  the part most people skip.
- The user says yes before any code.
- The `vertical-slices` skill then builds one thin end-to-end path per PR, never layer by layer.

---

## D. Context engineering

- The context window is the only primitive: **right tokens, not more tokens**. Nothing wrong
  in it, nothing missing, as small as possible.
- **Put facts in the repo as markdown** so the agent reads them with normal file reads:
  - `docs/DECISIONS.md` — explicit decisions, "we never break this contract; we ship v2"
  - `docs/EXTERNAL.md` — env var names, services, accounts, emails, test data (names, never
    secret values)
  - `docs/FEATURE_MAP.md` — how to reach every feature in the running app
  - `docs/PLAN.md` — source of truth
  Avoid "turn on MCP X and read the last issues" instructions — they waste attention. Fetch
  deterministically with a hook/script at session start (free: CPU, not inference).
- **Dumb zone:** around half the window (~100–120k tokens) results drift. Write what you
  learned into a handoff doc, start a fresh session from it. Do not push through.
- **Context anxiety:** as the window fills, models cut corners and rush. Fresh subagents with
  one bounded task + one spec beat one giant session (GSD's lesson). Externalize state so a
  fresh subagent can reconstruct exactly what it needs.
- **BMAD for ambiguity** (roles + heavy spec + artifacts, complex/risky work); **GSD for
  execution** (clear direction, break into bounded tasks, fresh subagents); **neither for
  small edits** — structure that outweighs the task is overhead. Method fits the problem.

---

## E. The trust ladder — climb in order

1. **In the loop** — you watch everything, you are the verifier. Can't parallelize.
2. **Verification skill + feature map** — the agent can boot the app, reach the feature, and
   check its own work. This is the first real unlock: it can now write *correct* code.
3. **Turn every failure into a check/skill** — hard layer first; watch tool calls to see the
   real failure mode (agents often never read the file they claim to reason about).
4. **Evals for skills** — rubric + isolated runs + judge from another model; keep what wins,
   delete what doesn't; re-run when the model changes.
5. **Background / cloud agents** — work continues without your laptop; the whole team benefits.
6. **Triggers** — crash / error spike / CI fail / user report → cloud agent reproduces (via
   the same verification skill) → PR.
7. **Automerge** — only when you'd trust the change from a stranger. Review on main.

Don't skip steps; each is earned by evidence. Jumping to many agents before trust just burns
tokens. Two-model review and LLM judges raise the floor ("both found 10 things"); keep the
judge narrow (yes/no rule-following), not "is this good code?".

**Test quality checks that beat vibes:**
- *Mutation check:* remove the source change, keep the new tests, run them — if they still
  pass, the tests test nothing.
- *Property-based tests* for invariants over thousands of inputs; *fuzzing* with an agent
  driving the real app; *golden vectors* across languages; *simulator gates* with numeric
  thresholds.

---

## F. Turning slop into gold

When a correction repeats, do not add a sentence to the prompt. Start at the top of the ladder in §B
and stop at the first layer that can hold the rule. The `slop-to-check` skill is the procedure. Clean
up the old copies too, because the next agent copies them as "the pattern".

### Common code problems → where each is stopped

| Problem | Stopped at | Example |
|---|---|---|
| Hallucinated file/symbol/API | skill + verify | Read before claim; cite `path:line`; run the test |
| Agent never opened the file it blames | skill | "Before you claim a cause, open the file and quote it" |
| Stale chat-narrating comments | lint / judge | Ban pure-narrative comments; keep only non-obvious *why* |
| Footgun pattern (useEffect, raw timer, raw SQL) | codebase + lint | Framework wrapper or banned-pattern check |
| Layer violation (UI→firmware, core→Arduino, app→network) | CI import graph | `check_boundaries.py` |
| Telemetry / new cloud dependency | CI | offline check / dependency check |
| Giant everything-PR | CI + process | PR size cap; one slice per PR |
| Tests that test nothing | CI | `mutation_check.py` |
| Silent drift from the plan after 12 turns | context rule | Acceptance criteria in the design doc; re-read before verify |
| Slop growth past half a context window | context rule | Handoff doc + fresh session |
| Agent "fixed" it twice and it's still broken | escalation rule | Stop, write down what's known, ask; don't third-shot |
| "Done" with no evidence | skill | Evidence table: criterion → command → actual output |

---

## G. Bottleneck rule (The Goal)

Optimizing a station that is not the bottleneck delivers nothing end-to-end. If review is the
bottleneck, more coding agents make it worse. If the tests are slow, a faster agent just waits
longer. Every week ask: **what is the one slowest step from "idea" to "value in users' hands"?**
Fix that; hold your nose at the rest. Measure: cycle time, rework rate, escaped bugs, PR size,
CI minutes. The human is also part of the loop: same feedback-loop physics, same dumb zone.

---

## H. What the sources disagree about (read both sides)

- **Read the code or not.** Dex: you will have to read it eventually; stop reading for months
  and the first hard bug costs weeks of slop archaeology. Lauren: with enough hard constraints
  + verification you can stop reading most code. Resolution: you can *stop reading* only in
  proportion to how much the machine checks. Keep the *logic* in your head either way.
- **Up-front vs execution.** BMAD (heavy spec, roles) vs GSD (fresh subagents, minimal
  ceremony). Resolution: use gates proportional to the cost of being wrong.
- **Plan vs vibe.** Pre-PMF, vibe to find what people pay for; post-PMF, the gates pay for
  themselves. Dex's own caveat: the system is "probably overkill" before product–market fit.
