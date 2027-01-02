---
name: pre-ship-security-audit
description: "Use before shipping, sharing or demoing an app, or when asked if it is safe. Attack a local copy first."
---

# Pre-ship security audit — attack your own app before someone else does

## When to Use

Use before deploying, demoing, or sharing an app the user built with agents — or when the user asks "is this safe?", "could someone get in?", or after changes to login, accounts, payments, uploads, or sharing links.

The user may not read code fluently. Explain findings in plain words and show how each was proven.

## The idea

From the source talk: "If you don't prompt the AI to do a security check or a pen test, it won't do it by itself." An automated scan only finds what it already knows to look for. The real check is doing the simple attacks a person would try, on your own copy, and seeing what gets in. This is verification, not a guarantee of safety.

## Workflow

1. **Scope first, on a local copy.** What is exposed, who should see what, what is sensitive, where secrets live. Ask up to three plain questions: Who should be able to use this? What must a stranger never see or change? Does it hold anything private? Run against localhost or a test copy, never the live site without permission.
2. **Start with the app's own defences on paper** — no code needed: what can a visitor reach without logging in; can one customer see another's data; can a stranger create an account or change an invoice; what happens on wrong passwords; what happens on weird uploads.
3. **Try the basics for real, on the copy.** Log in as two different test users and swap the id in the address bar. Submit a change without the form's hidden token. Try to reach an admin page by typing the address. Hammer wrong passwords ~10 times. Upload a file that isn't what its name says, a huge file, and one with a strange name like `../../x`. Use a quote character in a search box and a long value. Try opening another customer's file link.
4. **Run whatever the project already has** — its tests, linter, any scanner installed — but treat scanner output as a prompt for questions, not the answer. Check the content type before believing a scary alert (a JSON response is not a web page).
5. **Untrusted files deserve their own pass.** If the app reads PDFs, spreadsheets, or uploads: build a test file stuffed with a `<script>` tag, an SQL-looking string, and template expressions, and push it through every path that reads files.
6. **Report, then fix the worst.** A short table: Finding · how it was shown · how bad (blocks ship / should fix / nice to have) · smallest fix. Then fix the highest item and add a check that would have caught it (`slop-to-check`) so it can't quietly come back.
7. **Close honestly:** what was tested, what wasn't, and that this is not a formal pentest.

## Guardrails

- Only attack apps the user owns or has permission to test. Local copies and test data by default.
- Never print secrets, keys, or passwords in reports; give the file and line.
- Don't run loud scans against servers you don't control.
- "No findings yet" is not "safe" — say what you didn't cover.
- A finding without a proof is a guess: show the request/response or the exact steps.
- Prefer the smallest fix; don't rewrite the app's security model in one session.
