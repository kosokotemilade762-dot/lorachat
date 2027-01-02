---
name: plan-before-code
description: "Use before building anything bigger than a one-file fix: talk it through, write a one-page design, get a yes, then lay out the skeleton."
---

# Plan before code

## When to use

- The user has an idea, feature or change to think through, or says "I asked what you thought and
  you started implementing".
- Any change bigger than a one-file bugfix: new feature, screen, message type, multi-file refactor.
- A project feels messy and needs its structure agreed again.

Skip it for typos, one-line fixes and throwaway scripts.

Decisions are cheapest before code exists. Agents type fast but invent structure when none is
given. The user may not read code fluently, so keep questions plain and do the engineering yourself.

**No code until the user says go.** In stages 1 and 2 the only files you write are the design doc,
`docs/DECISIONS.md` and `docs/GLOSSARY.md`. If the user says "just build it", save what was decided
and move on.

## Stage 1: Talk

1. Start in a fresh session. Read `docs/PLAN.md`, `docs/DECISIONS.md` and the relevant code first.
2. Ask plain questions, one at a time, three at most on screen: who is it for, what does done look
   like, where does it run, what data does it keep, what must never happen. If the user can't
   answer, propose a default and record it as a default.
3. Say back what you understood in the user's own words, so they can correct it.
4. If a word means different things to each of you, settle it with `references/glossary.md`.
5. Record decisions with a one-line reason in `docs/DECISIONS.md`. No transcripts.

Stage 1 ends when every open question is answered, or parked with a default.

## Stage 2: Design

1. Copy `docs/DESIGN_TEMPLATE.md` to `docs/design/<feature>.md` and fill it in. It covers the
   product page, the pieces, the file map, types and signatures, the call path, the tests, the
   uncertain choices and the slices.
2. **Stop and show the user.** Give the plain-language page first, then ask about the uncertain
   choices and the file map. Write the answers into the doc.
3. When the user says yes, set the status to `approved`.

If the plain-language page runs past one page, the scope is too big. Suggest the first slice instead.

## Stage 3: Skeleton (new project or new module only)

1. Create the folders and stub files from the file map, with the agreed names and signatures and no
   logic (`raise NotImplementedError`, `throw UnimplementedError()`).
2. Put a short `README.md` in each major folder: what lives here, what it may talk to, what is off
   limits and what to use instead.
3. Add one realistic example input and expected output for each tricky part.
4. Show the tree: "Does this match how you pictured it?" Fix the picture before any code.

Then hand over to `vertical-slices`.

## Rules

- The file map and signatures are a contract. The builder asks before adding a file or changing one.
- Fit the project's existing language, framework and test runner. Never pick a new one unasked.
- A new dependency, a contract change (wire format, schema, API) or a data-model change needs its own
  entry in `docs/DECISIONS.md` and the user's yes.
- If you can't name the test that proves a criterion, it isn't testable yet. Say so.
- If the user is only asking what you think, keep it a conversation.
