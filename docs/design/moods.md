# Mood rings and calmer animations

Status: approved · Approved by: Timmy (chat, 2027-01-01: "yes"; 2027-01-01: "start on the mood rings") · Date: 2027-01-01
Format: PROTOCOL.md, to be written in step 3 · Decision: #140

## Part 1. The plain-language page

- **Problem:** at a festival you can't see how a friend is doing, or whether this is a good moment to come over, without asking.
- **What it does:** you pick a mood. Friends see a soft glowing ring with a small symbol around your picture, for up to 2 hours.
- **Success, one number:** two phones in a group show the same mood within 2 minutes in at least 18 of 20 tries.
- **What the user sees:** no mood, no ring. Big pictures (chat header, profile, picker) also say the mood in words. In lists, tapping the
  ring says which mood it is and how old. It dims over 2 hours, then goes away.
- **Must do:** every mood has its own color, symbol and movement, so color is never the only sign. Only your groups and DMs can read it.
- **Must never do:** look like an SOS, send one, share a place or mute anything; go in an ANNOUNCE; slow down messages; loop in a chat list.

**Moods:** Hyped, Chill, Happy, Tired, Overwhelmed, In the pit, Getting food, At the bar, Bathroom, Heading out, Come find me,
Need a break, Don't disturb, Low battery. Plus one you make yourself: a color, a symbol and up to 16 bytes of text.

**Done when**

- M1: Each mood has its own color, symbol and movement. No color is close to SOS red; each has 3:1 contrast in dark and light mode.
- M2: With Reduce Motion (iPhone), Remove animations (Android) or our own switch, rings are still.
- M3: In lists a ring is still, and moves once when the mood changes. In a chat header it swirls once, then rests.
- M4: Two taps set a mood. Nothing is ever sent without a tap.
- M5: Two phones show the same mood and dim at the same time. Somebody outside the group can't read it.
- M6: An app from before this still reads every message.
- M7: Text delivery drops by at most 2 points in the simulator (average over the layouts).
- M8: A list of 50 chats scrolls smoothly on the owner's Android phone.
- M9: Remade animations show the same states as before; the owner compared old and new before the old ones went.
- M10: The mascot and the message path show only what really happened.

## Part 2. The pieces

| Component | Job | May talk to | Must not talk to |
|---|---|---|---|
| `mood/mood.dart` | What a mood is: kind, words, color, symbol | nothing | widgets, radio |
| `ui/widgets/mood_symbol.dart` | Draws the symbols, our own | `app_colors` | chats |
| `ui/widgets/mood_ring.dart` | The ring around a picture, and when it moves | `app_motion` | chats, radio |
| `protocol/mood_payload.dart` (step 3) | Bytes to mood and back | `frame.dart` | Flutter |
| `chat/service/moods.dart` (step 3) | When to send, whose mood is newest | link, store | widgets |

**On the air (step 3):** a new frame type 12 `MOOD`, laid out like ROOM_MSG or DM. Boards don't know it and pass it on below
messages, so moods work without new firmware (but see U6). Never inside a message, no receipt, no retries. Older apps ignore it.
Plaintext: `user_id` 4, `sent_at` 4, age 1 (steps of 30 s, 0 to 239), mood 1 (0 cleared, 1 to 14, 254 answer, 255 own).
Own adds color 1, symbol 1, text 1 to 16 bytes UTF-8. An answer adds 1 (1 Wave, 2 Same, 3 On my way, 4 You OK?) and the mood answered 1.
Answers only go in a DM, so it's clear who is meant; one in a group is ignored. They go out at once, at most one per person in 5 minutes; until
then the app says you already answered. They don't count as a mood below: not for the limit, not for which mood wins. A second copy (same person, same `sent_at`) is ignored.

**Which mood wins:** a phone remembers the newest `sent_at` per person and chat, also of a cleared mood, and ignores anything older or the
same. If that newest one is more than 5 minutes in the future, their clock was wrong: then one from within 5 minutes of now counts
(the idea of PROTOCOL.md §3.6.2, "Old copies"). An unknown mood is ignored.

**How old it is:** the age in the update, plus how long it was on its way, plus the time since it arrived. On its way counts only for the
internet, where a note can wait for hours: arrival minus the note's `at` (PROTOCOL.md §8), never below 0. A frame that a board kept arrived
when the board heard it (now minus its `age_s`), not when the phone got it. From 2 hours on a mood isn't shown.

**Between networks:** phones that bridge pass moods on like group messages and DMs, with the same turns and limits, and below messages.

- Bluetooth and LoRa: type 12 is added to the types allowed in `BRIDGED` (PROTOCOL.md §3.10, §7). Only an updated bridge phone does it.
- LoRa or Bluetooth to the internet: the note's `at` is when the mood was heard (for one a board kept: now minus its `age_s`), not when
  the note is made, so the wait still counts.
- Internet to LoRa: as for messages, nothing whose `at` is over 2 minutes ago (§8.4). `BRIDGED` can't carry that
  time, and the age is sealed, so there a mood can look up to 2 minutes newer and stay that much longer. That's accepted.

With no updated bridge near, a mood stays on its own network. Step 3 checks M7 with the bridges on.

| Example | Plaintext |
|---|---|
| Hyped, now | `A1B2C3D46955B9000001` |
| Cleared | `A1B2C3D46955B9000000` |
| Own, "Dancing", 10 min old | `A1B2C3D46955B90014FF030744616E63696E67` |
| Wave to Hyped | `A1B2C3D46955B90000FE0101` |

Refused: age 240 or more, empty text or more than 16 bytes, bad UTF-8.

**How often:** 60 s after the last change or on leaving the app; at most one per chat in 5 minutes, newest only; to groups and up to 3 DMs
active in the last 2 hours.

| If this fails | User sees | Recovery |
|---|---|---|
| The update is lost | the old mood, dimming, or none | the next change; after 2 h it's gone anyway |
| The sender's clock is wrong | the right age over LoRa and Bluetooth, which don't use it; over the internet it can be off | the next mood after the clock is right |
| A phone comes online hours later | no old moods | none needed |

## Part 3. The build

**Uncertain choices**

| # | Choice | Decision |
|---|---|---|
| U1 | Inside a message or a frame of its own | Of its own: older apps would drop the whole message (owner, 2027-01-01) |
| U2 | Message effects 8 to 14 | bounce, sway, hop, droop, wobble, glide, settle (owner, 2027-01-01) |
| U3 | Ring in a chat header | swirls once, then rests (owner, 2027-01-01) |
| U4 | Moods over the internet too, new since #135 | Yes (owner, 2027-01-01): same groups and DMs, same limits, sealed like messages. Never for a "Radio only" group |
| U5 | The mascot | **Open.** The owner picks one of 3 sketches before step 6 |
| U6 | A board without a phone keeps 32 frames, and today's firmware would keep moods too (`phone_inbox.cpp`, `keeps`). When it's full, a group's mood can push out an unread group message, and one to a DM can push out an unread DM | **Open. Ask before step 3.** A: one line of firmware so boards don't keep moods; boards without it still work, with this limit. B: accept it. Recommended: A |

**Steps.** One or more small PRs each.

- [ ] S1: ring, symbols and colors with made-up moods, on a preview page in the design gallery
- [ ] S2: picker, dimming, suggestions, our own motion switch, still in battery saver; only on your own phone
- [ ] S3: PROTOCOL.md and vectors, then sending, receiving and answers
- [ ] S4: remake the existing animations (messages; board and signal; screens and tab bar)
- [ ] S5: mood bubbles
- [ ] S6: the living mascot
- [ ] S7: message path, and pictures that react

**S1, file map.** Two PRs: the ring, then the preview page.

| Path | New/Change | Job |
|---|---|---|
| `app/lib/mood/mood.dart` | new | `MoodKind`, `Mood` |
| `app/lib/theme/app_colors.dart`, `app_motion.dart` | change | mood colors, ring timings |
| `app/lib/ui/widgets/mood_symbol.dart`, `mood_ring.dart` | new | drawing and movement |
| `app/lib/ui/screens/mood_preview_screen.dart` | new | every ring side by side |
| `app/lib/ui/screens/gallery_screen.dart` | change | the way in |
| `app/test/ui/mood_ring_test.dart`, `mood_preview_test.dart` | new | M1, M2, M3 |
| `docs/FEATURE_MAP.md`, `docs/UI_GUIDELINES.md` | change | where it is, the rules |
