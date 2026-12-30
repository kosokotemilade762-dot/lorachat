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
| S5: two phones | `missed-10-two-phones` | #48, on #47 | app tests green |
| S6: what you see | `missed-11-what-you-see` | #49, on #48 | app tests green |
| S7: onward and limits | `missed-12-onward` | #50, on #49 | app tests green |
| S8a: LoRa "Get the last 5", asking and answering | `missed-13-last-five` | #51, on #50 | app tests green |
| S8b: its line in the chat, simulator | `missed-14-catch-up-line` | #52, on #51 | app tests green |
| S9: picture previews over Bluetooth | `missed-15-previews` | #53, on #52 | app tests green |
| S10: photos over one link | `missed-16a-photo-link` | #54, on #53 | app tests green |
| S10: photos in the database (version 12) | `missed-16b-keep-photos` | #55, on #54 | app tests green |
| S10: photos in direct messages | `missed-16-photos` | #56, on #55 | app tests green |
| S10: making and showing photos | `missed-17-photo-screens` | #57, on #56 | app tests green |
| S11: help pages, docs, phone test | `missed-18-help-and-docs` | #58, on #57 | app tests green |
| Fixes from our own review | `missed-19-review-fixes` | #59, on #58 | app tests green |
| CodeRabbit: relay cache, simulator | `missed-20-board-fixes` | #60, on #59 | app and board tests green |
| CodeRabbit: missed messages over Bluetooth | `missed-21-history-link` | #61, on #60 | app tests green |
| CodeRabbit: missed messages in the chat | `missed-22-history-chat` | #62, on #61 | app tests green |
| CodeRabbit: photos | `missed-23-photo-fixes` | #63, on #62 | app tests green |

**Open question to the owner:** the "Votes and pins" simulator check (seed 1, limit 4 points) fails by one lost receipt. Over 8
layouts the relay cache makes no difference. Proposal in #40: the average of 6 layouts, limit 2 points. Don't change the check
without his yes. #40 to #59 show the red `mesh-core` check; from #60 on it is green, with the check unchanged.

**All slices are built and reviewed**, by us and by CodeRabbit (2026-12-30, #39 to #57 and #59; its findings are fixed in #60 to #63, not in the
pull request they were found in). **Next:** CodeRabbit on #60 to #63, then the owner's `docs/PHASE_HISTORY.md`, after tests 1 to 6 of
`docs/PHASE_BLUETOOTH.md`. Merge nothing. `tmp-debug-s8` is a scratch branch with code broken on purpose: never merge it.

**Second question to the owner** (CodeRabbit on #48): the group codes in `HIST_ROOMS` can be recorded and played back. Somebody who pretends to be a
member can then see that two people share a group, not read anything. The fix changes the messages between phones (both
sides put the other's `nonce` in the code), so it needs his yes. It is cheap now, before anybody has the update.

**Known:** two screenshot tests fail when asked for with `[shots]`: `big_update_shots_test.dart` dark (an SOS starts Bluetooth, which tests don't have) and
`screenshots_test.dart` after "Join room". The other nine pass. They aren't part of the normal checks.
The simulator averages over layouts with `--compare --layouts N`. Next free decision number: 134.
Tests: `history_sync_test.dart` has three phones, each with a board; `history_exchange_test.dart` plays the other phone by hand.
`tools/gen_vectors.py` needs `argon2-cffi` and `cryptography` from pip.

**Tests that need a group:** `app/test/support/group.dart`. A group asks for its places 2 to 20 s after joining or connecting (up to 10 min later if it asked shortly before, and again 30 s after a failed try), and the
demo people chat in #crew every 18 to 35 s: tests that count frames or unread messages have to allow for both.

**Working here**
- Flutter can't run in the cloud session (its download sites are blocked): push and read the "Tests" job. The board tests and
  the simulator build and run locally.
- `gh pr create` is blocked: use `gh api repos/<owner>/<repo>/pulls`.
