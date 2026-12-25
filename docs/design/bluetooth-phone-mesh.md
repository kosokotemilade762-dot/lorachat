# Bluetooth phone mesh

Status: approved (slices 1 to 4) · Approved by: Timmy · Date: 2026-12-24
("using the agent workflow you will add this to lorachat"; "Run slice 2 and 3 do everything until
completed then I will test"; "continue and do slice 4"). Rules marked *default* were filled in by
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
| `lib/link/phone_mesh_link.dart` | Who is linked, and passing frames on; looks like a board to the chat code | know about chats, send to a board |
| `lib/link/switchable_node_link.dart` | Board, demo or phones; back to the board by itself | |
| `lib/link/phone_offer.dart` | When to ask (S2) | switch by itself |
| `lib/chat/` | Which network a message goes out on, and answers back the way it came | pass on others' frames |
| `lib/location/location_service.dart` | Extra updates for phones nearby; SOS and "I'm safe" on both (S3) | |
| `lib/ui/widgets/phone_offer_card.dart`, `screens/phone_mode_help_screen.dart` | The question, and "How it works" | |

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
| U4 | A phone with a working board also listens on Bluetooth | Timmy: yes (S2). *default:* also one whose board just died, or it would miss an SOS |
| U5 | My own message while my board works and a phone is near | *default:* LoRa as always, plus a copy to the phone (DECISIONS #105) |
| U6 | "While someone is actively finding you" | *default:* while someone who gets the location is in Bluetooth range: every 12 s. The app can't know that a friend has Find open without a new message type |
| U7 | "I'm safe" when a phone that got the SOS has left | *default:* wait up to 30 minutes for it |
| U8 | More than 5 phones in one spot | Open: 5 that are all linked to each other leave no link for a sixth |

**Slices.** "Pass test" numbers are the ones on Timmy's idea page. S1 to S4 are one PR: Timmy
asked for them before his test. From S5 on, one PR each, after he has tested the one before.

- [ ] **S1 (built, not phone-tested): direct chat, apps open, both boards off.** Switch on the Board tab. Idea page tests 1
  (50 DMs each way) and 7 (board back, for the phone whose board returns). In
  `docs/PHASE_BLUETOOTH.md` those are tests 2 and 5.
- [ ] **S2 (built, not phone-tested): ask-first card, "How it works", live count banner, and listening while your board works.**
  Asks after ~30 s without the board, once per disconnect. Pass tests 2, 3, 7.
- [ ] **S3 (built, not phone-tested): location and SOS.** An SOS skips the question. "I'm safe"
  reaches phones nearby even if the board came back meanwhile. Pass tests 9, 10, 11.
- [ ] **S4 (built, not phone-tested): relaying and relay canceling.** TTL up to 7. Pass test 4 (3 phones).
  DECISIONS #107.
- [ ] **S5: history sync** for rooms, last 6 h. Pass test 5.
- [ ] **S6: couriers** for DMs, 3 phones, 24 h, text only. Pass test 6.
- [ ] **S7: "getting warmer".** Pass test 12. Android's "never for location" promise on Bluetooth
  scanning (`AndroidManifest.xml`) has to be reconsidered first.

Background use (pass test 8: iPhone background modes, Android foreground service) isn't in the build
order yet. Photos stay board-only until a slice adds them.
