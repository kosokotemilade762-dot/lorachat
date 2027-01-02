# Handoff: missed messages, no public chat, photos

Design and slice list: `docs/design/missed-messages.md` (approved by Timmy, 2026-12-30). He asked for all of it to be
built in one go, one stacked pull request per slice, CodeRabbit only when all code is written, and nobody merges but him.

| Slice | Branch | Pull request | State |
|---|---|---|---|
| S1a: screens | `missed-1-no-public-chat` | #39, on `places-6-find` | green |
| S2: relay cache | `missed-2-relay-cache` | #40, on S1a | one check red, waiting for the owner, see below |
| S1b: tests use a group | `missed-3-tests-in-a-group` | #41, on S2 | app tests green |
| S1b: only an SOS goes to everyone | `missed-4-only-sos` | #42, on #41 | app tests green |
| S1c: Public SOS label, settings, passwords | `missed-5-sos-label` | #43, on #42 | app tests green |
| S1c: sheets without a public variant | `missed-6-no-public-variants` | #44, on #43 | app tests green |
| S3a: formats for missed messages | `missed-7-history-formats` | #45, on #44 | app tests green |
| S3b: formats for photos | `missed-8-photo-formats` | #46, on #45 | app tests green |
| S4: keep the last 6 hours | `missed-9-keep` | #47, on #46 | app tests green |
| S5: two phones | `missed-10-two-phones` | #48, on #47 | see the pull request |
| S6: what you see | not started | goes on top of #48 | next |

**Open question to the owner:** the "Votes and pins" simulator check (seed 1, limit 4 points) fails by one lost receipt. Over 8
layouts the relay cache makes no difference. Proposal in #40: the average of 6 layouts, limit 2 points. Don't change the check
without his yes. Every pull request on top of #40 shows the same red `mesh-core` check.

**S6, what to do** (part C, "What the user sees", and "Watch out for"): `service/history.dart` `_missed` uses `_addIncoming` and `_onExt`
like a live message, so missed messages now land at the end, buzz one by one and an urgent one rings. S6: put them in by time
(`heardAt`), mark them "Missed · from Kofi's phone" (in the message's `extra`), one quiet notification per sync, no urgent alarm (C8).
`link/history_exchange.dart` calls `onItem` with whose phone it came from; it doesn't say yet when a sync is over.
S7: again at most once a minute when a sync brought something new (C4), pace (C9), junk limits. Next free decision number: 130.
Tests: `history_sync_test.dart` has three phones, each with a board.
`tools/gen_vectors.py` needs `argon2-cffi` and `cryptography` from pip.

**Tests that need a group:** `app/test/support/group.dart`. A group asks for its places 2 to 20 s after joining or connecting, and the
demo people chat in #crew every 18 to 35 s: tests that count frames or unread messages have to allow for both.

**Working here**
- Flutter can't run in the cloud session (its download sites are blocked): push and read the "Tests" job. The board tests and
  the simulator build and run locally.
- `gh pr create` is blocked: use `gh api repos/<owner>/<repo>/pulls`.
