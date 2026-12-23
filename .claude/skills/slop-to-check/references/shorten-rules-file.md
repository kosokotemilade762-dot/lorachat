# Shorten a rules file

Use this when `CLAUDE.md` or `AGENTS.md` is too long, `check_rules_file.py` fails, or agents keep
ignoring what the file says. Every line is loaded into every session, and an agent can still forget it.

Work on a branch. **Change nothing until the user has seen the sorted table.**

## 1. Collect

List every separate rule or fact in `CLAUDE.md`, `AGENTS.md`, the files they pull in with `@imports`,
and `.claude/rules/`. One row each, with `path:line`. Split a paragraph that holds several rules.
Mark duplicates and contradictions.

## 2. Sort

Take the first row that fits:

| Verdict | When | Then |
|---|---|---|
| **Delete** | Out of date, a duplicate, never relevant, too vague to act on ("write clean code"), or plain from the code or config | Remove it |
| **Make it a check** | A program could tell whether it was broken: an import, a banned call, a format, a size, a required test | Follow the main workflow in `SKILL.md` |
| **Move it to docs** | True and useful, but only for some tasks: background, how-tos, lists, names of services, history | Put it in the right file and leave a one-line pointer |
| **Keep** | Needed in almost every session and no check can hold it: what the project is, the command that runs all checks, when to stop and ask | Shorten to one line, two at most |

Where things go:
- decisions: `docs/DECISIONS.md` · how to reach a screen: `docs/FEATURE_MAP.md` · services and variable
  names: `docs/EXTERNAL.md` · meanings of words: `docs/GLOSSARY.md`
- rules for one part of the code: a `CLAUDE.md` or `AGENTS.md` in that folder. For Claude Code only, a
  file in `.claude/rules/` with a `paths:` header also works. Both load only when that part is touched.
- Write the pointer as a plain path in backticks, with when to read it: "Before touching the radio
  code, read `docs/<radio notes>.md`". An `@import` loads every time, so it saves nothing.

Take care with:
- **Contradictions.** Check which one the code follows, then ask the user. Never pick silently.
- **Safety rules** (secrets, crypto, deleting data, production, permissions). Never delete one because
  it looks obvious. Keep a one-line version even when a check covers it.
- **"The agent does this anyway."** That is a guess until tested. Use `eval-skill`, or keep the rule.

## 3. Show the user

Give the totals first, then the table: rule in plain words, `path:line`, verdict, reason. Ask about the
contradictions and every deletion you are unsure of. Wait for the yes.

## 4. Apply, in this order

1. Move text to docs and add the pointers.
2. Build the checks, one at a time. Prove each one fails on a bad example **before** removing the
   sentence it replaces. If it can't be built now, keep the sentence.
3. Delete the rest and shorten what stays.
4. Run `python3 tools/factory/check_rules_file.py`, and check that every pointer opens a real file.

## 5. Report

Before and after size, the count for each verdict, the checks built with proof, and anything still
undecided. Every original rule must appear in the table, so nothing disappears without a reason.
