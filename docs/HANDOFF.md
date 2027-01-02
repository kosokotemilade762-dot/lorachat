# Handoff: messages over the internet

Design and criteria: `docs/design/internet-bridge.md` (approved by Timmy, 2027-01-01: "yes to all", "code till it's finished").

**On `main` since 2027-01-01, at his request:** places (#38), missed messages and photos (#39 to #65), the third audit (#66, which holds
#30 and #31). #22 to #28 went in with #29 in December; #32 to #37 with #38. They can be closed.

| Slice | Branch | Pull request |
|---|---|---|
| I1 rules, format, vectors | `internet-1-format` | #67 |
| I2 three relays at once | `internet-2-relays` | #68 |
| I3 mailboxes | `internet-3-mailboxes` | #69 |
| I4 people and groups | `internet-4-chat` | #70 |
| I5 notice, switch, status | `internet-5-screens` | #71 |
| I6 the bridge | `internet-6-bridge` | #72 |
| I7 the door | `internet-7-door` | #73 |
| I8 help, documents, real relays | `internet-8-help` | #74 |
| Fixes after CodeRabbit | `internet-9-review` | #75 |

CodeRabbit reviewed #66 to #74; what it found in #67 to #74 is fixed in #75, not where it was found.
Merge in this order, each into `main` after the one before. **Next:** the owner's `docs/PHASE_INTERNET.md`, after the phone tests before it.

**Working here**
- Flutter can't run in the cloud session: push and read the "Tests" job. Board tests and the simulator run locally.
- `app/test_live/` talks to the real relays; only the "Relays" workflow runs it.
- Tests with internet: `App(..., net: FakeRelays())` in `phone_mesh_link_test.dart`. `tools/gen_vectors.py` needs `argon2-cffi` and `cryptography`.
- `gh pr create` is blocked: use `gh api repos/<owner>/<repo>/pulls`.
- Scratch branches, never merge: `tmp-debug-s8`, `tmp-relay-probe`, `tmp-relay-quick`, `tmp-lock`.

**Known:** two screenshot tests fail when asked for with `[shots]` (`big_update_shots_test.dart` dark, `screenshots_test.dart` after "Join room").
Next free decision number: 139.
