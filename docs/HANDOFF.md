# Handoff: missed messages, no public chat, photos

Design and slice list: `docs/design/missed-messages.md` (approved by Timmy, 2026-12-30). He asked for all of it to be
built in one go, one stacked pull request per slice, CodeRabbit only when all code is written, and nobody merges but him.

| Slice | Branch | Pull request | State |
|---|---|---|---|
| S1a: screens | `missed-1-no-public-chat` | #39, on `places-6-find` | green |
| S2: relay cache | `missed-2-relay-cache` | #40, on S1a | one check red, waiting for the owner, see below |
| S1b: tests use a group | `missed-3-tests-in-a-group` | #41, on S2 | app tests green |
| S1b: only an SOS goes to everyone | `missed-4-only-sos` | #42, on #41 | app tests green |
| S1c: Public SOS label, settings, passwords | `missed-5-sos-label` | #43, on #42 | see the pull request |
| S1c: sheets without a public variant | `missed-6-no-public-variants` | #44, on #43 | see the pull request |
| S3: formats for C, D and E | not started | goes on top of #44 | next |

**Open question to the owner:** the "Votes and pins" simulator check (seed 1, limit 4 points) fails by one lost receipt. Over 8
layouts the relay cache makes no difference. Proposal in #40: the average of 6 layouts, limit 2 points. Don't change the check
without his yes. Every pull request on top of #40 shows the same red `mesh-core` check.

**S3, what to do**
- `protocol/PROTOCOL.md` first: §3.6.3 subs 15 `HIST_REQ`, 16 `HIST_MSG`, 17 `PHOTO_INFO`; §7.3 kinds 0x04-0x08; §7.4 the
  204-byte limit; new §7.8; group code in §5. Then `tools/gen_vectors.py` (needs `argon2-cffi` and `cryptography` from pip), then
  `vectors.json`, then the Dart codecs. The boards don't read any of these, so there is no C++ codec.
- Next free decision number: 127. Database: version 10 now, 11 in S4.

**Tests that need a group:** `app/test/support/group.dart`. A group asks for its places 2 to 20 s after joining or connecting, and the
demo people chat in #crew every 18 to 35 s: tests that count frames or unread messages have to allow for both.

**Working here**
- Flutter can't run in the cloud session (its download sites are blocked): push and read the "Tests" job. The board tests and
  the simulator build and run locally.
- `gh pr create` is blocked: use `gh api repos/<owner>/<repo>/pulls`.
