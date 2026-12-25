# Bluetooth phone mesh

Status: approved (slice 1 only) · Approved by: Timmy · Date: 2026-12-24
("using the agent workflow you will add this to lorachat"). Rules marked *default* were filled in by
the agent and are Timmy's to change.

## Part 1. The plain-language page

- **Problem:** when your board is dead, LoRaChat can't send anything, even to a friend 5 m away.
- **What it does:** LoRa stays the main way to talk. When there is no board, phones message each
  other directly over Bluetooth, later through other phones, in the same chats.
- **Success, one number:** 50 DMs each way with both boards off, all delivered, no duplicates.
- **Must do:** ask before switching (except for an SOS); go back to LoRa when the board is back; keep
  identity, contacts, chats and encryption the same.
- **Must never do:** pass Bluetooth traffic to LoRa, change the firmware, use a server.
- **Limits:** short range (to be measured). Everyone needs LoRaChat running. iPhones in a pocket will
  be slower and less reliable.
- **Done when:** Timmy's 12 pass tests, listed under the slices below.

## Part 2. The pieces

| Component | Job | Must not |
|---|---|---|
| `lib/protocol/phone_message.dart` | Messages and pieces between phones (PROTOCOL.md §7) | import Flutter |
| `lib/link/phone_transport*.dart` | Bluetooth in both roles, with `universal_ble` | know about messages |
| `lib/link/phone_mesh_link.dart` | Who is linked; looks like a board to the chat code | know about chats |
| `lib/link/switchable_node_link.dart` | Board, demo or phones; back to the board by itself | |
| `lib/chat/` | Unchanged apart from where a person's frames go | know which link it uses |

Main path: composer → `ChatService.sendText` → `SwitchableNodeLink` → `PhoneMeshLink.submit` →
pieces → the other phone's `PhoneMeshLink` → `ChatService` → DM_ACK the same way back.

| If this fails | User sees | Recovery |
|---|---|---|
| Nobody in range | "Looking for LoRaChat phones…", composer off | Links up by itself |
| Friend walks away | DM "failed" | Sent again when they are back (within 1 hour) |
| Bluetooth off or no permission | The reason, "Try again", "Open settings" | Starts again when Bluetooth is on |

## Part 3. The build

**Corrections to the idea page, from the code:** the frame overhead is 13 bytes, not 14. The app uses
`flutter_reactive_ble`, not `flutter_blue_plus`; it is also central only. Live location is sent every
2 minutes today, so 10–15 s is a new rule for Bluetooth only.

| # | Choice | Decision |
|---|---|---|
| U1 | Library that makes a phone findable | *default:* `universal_ble`, for phone links only (DECISIONS #104) |
| U2 | Address of a phone with no board | *default:* from its `user_id`, so nothing new is announced or saved |
| U3 | Two phones that both connect | *default:* higher `user_id` keeps its link |
| U4 | A phone with a working board also listens on Bluetooth | Timmy: yes. Not in slice 1, see S2 |

**Slices.** "Pass test" numbers are the ones on Timmy's idea page. One PR each, in his order. The next one starts after he has tested the one before.

- [ ] **S1: direct chat, apps open, both boards off.** Switch on the Board tab. Idea page tests 1
  (50 DMs each way) and 7 (board back, for the phone whose board returns). In
  `docs/PHASE_BLUETOOTH.md` those are tests 3 and 8.
- [ ] **S2: ask-first card, "How it works", live count banner, and listening while your board works.**
  Asks after ~30 s without the board, once per disconnect. Pass tests 2, 3, 7.
- [ ] **S3: location and SOS.** An SOS skips the question. "I'm safe"
  reaches phones nearby even if the board came back meanwhile. Pass tests 9, 10, 11.
- [ ] **S4: relaying and relay canceling.** TTL up to 7. Pass test 4 (3 phones).
- [ ] **S5: history sync** for rooms, last 6 h. Pass test 5.
- [ ] **S6: couriers** for DMs, 3 phones, 24 h, text only. Pass test 6.
- [ ] **S7: "getting warmer".** Pass test 12. Android's "never for location" promise on Bluetooth
  scanning (`AndroidManifest.xml`) has to be reconsidered first.

Background use (pass test 8: iPhone background modes, Android foreground service) isn't in the build
order yet. Photos stay board-only until a slice adds them.
