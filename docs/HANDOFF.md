# Handoff: missed messages, no public chat, photos

Design and slice list: `docs/design/missed-messages.md` (approved by Timmy, 2026-12-30). He asked for all of it to be
built in one go, one stacked pull request per slice, CodeRabbit only when all code is written, and nobody merges but him.

| Slice | Branch | Pull request | State |
|---|---|---|---|
| S1a: screens | `missed-1-no-public-chat` | #39, on `places-6-find` | green |
| S2: relay cache | `missed-2-relay-cache` | #40, on S1a | one check red, waiting for the owner, see below |
| S1b: chat code | not started | goes on top of S2 | next |

**Open question to the owner:** the "Votes and pins" simulator check (seed 1, limit 4 points) fails by one lost receipt. Over 8
layouts the relay cache makes no difference. Proposal in #40: the average of 6 layouts, limit 2 points. Don't change the check
without his yes.

**S1b, what is left of part A**
- `ChatService`: `sendText`, `react`, `sendPin`, `sendLive` refuse `meshRoomId`. `sendSos` keeps using it.
- `receiving.dart` `_onRoomMsg`: under the #mesh key only `inner.sos != null` counts. No ROOM_ACK, no bubble for the rest.
- First start after the update: delete everything in `room:#mesh` that isn't an SOS, once.
- "Public SOS" as the name in lists (`Conversation.title` is also the key's name, so add a display name).
- Settings: no "Notify for #mesh". Share sheet and send options: no public variant.
- New rooms need a password (`joinRoom`); rooms without one that exist keep working.
- Demo people talk in #crew; Kofi's answer to an SOS becomes a DM.
- About 15 test files use #mesh as "some room": move them to a group. More than 20 files: split again.

**Working here**
- Flutter can't run in the cloud session (its download sites are blocked): push and read the "Tests" job. The board tests and
  the simulator build and run locally.
- `gh pr create` is blocked: use `gh api repos/<owner>/<repo>/pulls`.
