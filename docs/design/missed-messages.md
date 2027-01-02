# Missed messages, no public chat, and photos over Bluetooth

Status: approved · Approved by: Timmy (chat, 2026-12-30) · Date: 2026-12-30
Covers slice S5 of `docs/design/bluetooth-phone-mesh.md`

Written from the code on `main` (`6201f47`), `places-6-find` and `audit2-identity`. Rows marked *default* were
filled in by the agent and are Timmy's to change.

**One build, five parts**

| Part | What | New app | New firmware |
|---|---|---|---|
| A | No public chat: the only public thing is the SOS | yes | no |
| B | Relay cache: boards hold DMs for people out of range | no | **yes, 0.8.0** |
| C | History sync over Bluetooth, for group messages | yes | no |
| D | "Get the last 5" over LoRa, for group messages | yes | no |
| E | Photos over Bluetooth, in DMs only | yes | no |

## Part 0. What the code has today

Searched: `main` in full, the unmerged branches for sync and catch-up code.
**Group message history sync doesn't exist on any branch.** `bluetooth-phone-mesh.md` has it as S5, not ticked, and
`hybrid-mesh.md` lists it under "Not in this design".

| What is there | Where | What it does | Closes the gap? |
|---|---|---|---|
| Room retries | `chat_service.dart`, `roomAckWaits` | Sent again after 15 s and 30 s if nobody confirms | No, only the first minute |
| DM retries | `chat_service.dart`, `defaultAckWaits` | 4 sends in about 75 s. If it failed in the last hour, once more when the person is heard | DMs only |
| Board inbox | `phone_inbox.h` | 32 frames, 1 hour, in the board's RAM, while the phone is away. Group messages are dropped first when full | Partly: your board must have heard them |
| Couriers | `couriers.dart` | Phones carry sealed DMs for 24 h | DMs only |
| Places catch-up | `place_sync.dart`, only on the `places-*` branches | "Here is what I have, send the rest", for map marks only | No, but the pattern is reused here |

Ideas from the November app plan (`claude/app-plan-lorachat.md`) that are **not** in the code: the board relay cache
(20 DMs for 30 min) and DM retries for up to 6 hours. The relay cache is now Part B.

## Part A. No public chat

**Decision (Timmy):** the only public feature is the SOS. #mesh goes away as a chat.

**What stays, out of sight:** the #mesh key and tag. The public SOS travels under them, so every phone can read it. The SOS
format doesn't change, and phones with an older app still get the alarm.

| Today | After |
|---|---|
| The first board you connect opens #mesh | Opens Chats, with "Make a group", "Scan an invite" and people nearby |
| New message → #mesh | Gone |
| #mesh in the chat list | "Public SOS", read-only, and only while it holds an SOS |
| SOS screen: "See replies in #mesh" | Gone. On the receiving phone, the SOS gets a **Message Sam** button that opens a DM |
| Share a position in #mesh | Gone: groups and DMs only |
| Settings: "Notify for #mesh" | Gone. An SOS always alerts |
| A room can be made without a password | *default:* new groups need a password or an invite, or they would be public too. Old ones keep working |
| Texts, reactions, pins and positions arriving in #mesh from older apps | Ignored: not shown, no receipt |
| Old #mesh messages on your phone | *default:* deleted at the first start after the update, except SOS |

**Still public after this:** your nickname and that you are nearby (ANNOUNCE). People need it to find and message each other.

**Must not break:** SOS sending, repeating, "I'm safe", signatures, and an SOS over Bluetooth. That is why the hidden room stays.

- A1: No screen lets you write, react or share a position to everyone. Only the SOS button does.
- A2: A public SOS from an old or new app still alarms on every phone in reach, and "I'm safe" ends it.
- A3: From the alarm, one tap opens a DM to that person, if their key is known. Otherwise the button says why not.
- A4: A text in #mesh from an older app doesn't show, notify or get a receipt.
- A5: After the update, old public texts are gone and old SOS entries are still there.

**Size of the change:** 32 test and screenshot files mention #mesh. Many only use it as "some room" and move to a group.

## Part B. Relay cache (boards)

- **Problem:** you DM Sam while he is out of range. Your phone tries 4 times in about 75 s. If you then walk away too, nobody is left to deliver it.
- **What it does:** boards in between keep a sealed copy of a DM nobody confirmed. When they hear Sam's board again, they send it.
- **Success, one number:** 5 DMs (what a board keeps per sender) sent while Sam's board is off, then the sender's board goes off too, and Sam's
  comes on within 30 min next to a third board: all 5 arrive, none shows twice. In the simulator, with 20 people: at least 92% of all DMs.

**Rules**

| Rule | Value |
|---|---|
| What is kept | DMs heard over the radio for another board. Not pictures, group messages, or DMs for phones with no board (couriers do those) |
| How many | 20, at most 5 per sending board, 30 min, in RAM (about 4.5 KB). When full, the oldest goes. A retry replaces its older copy |
| Dropped when | Its DM_ACK is heard, 30 min pass, or it was sent twice |
| When it is sent | A frame **straight from** the recipient's board is heard (no relay between), and the DM is at least 2 min old, so the sender's own tries are over |
| How | Unchanged, but one hop only (TTL 0), after a random 0-5 s. If another board sends the same copy first, this one cancels. Changed while building: with TTL 3 about 20 boards sent each DM again, and group delivery with 50 people fell by 3 points |
| Limits | The normal relay limits count. At most 1 per 5 s, and none while the channel is over 30% busy |
| The receipt | If this board sent the DM from its cache, it keeps the DM_ACK too, and sends it once when it hears the sender again |

- B1: The success case above, in the simulator and on 3 boards.
- B2: A DM that was confirmed is never sent from the cache.
- B3: The sender's "failed" turns into "delivered" when the receipt comes back.
- B4: With 50 people in the simulator, live DM and group delivery drop by at most 1 point.
- B5: Boards with 0.7.0 and 0.8.0 work together.

**Limits to know**

- **It can't help group messages.** A board has no group keys, so it can't tell who is in a group or who missed something. Parts C and D do that.
- It only helps when a board that kept the DM hears Sam **directly**.
- It needs a third board. With two boards there is nobody in between.
- Turning a board off empties its cache.
- A board can't check whether a receipt is real, so somebody could fake one and make boards drop a DM. The same is true for couriers.

## Part C. History sync over Bluetooth

- **Problem:** you were out of range or your board was off, and the group agreed on a meeting spot. You never see it.
- **What it does:** when two phones of the same group come within Bluetooth range, each gives the other the group
  messages it missed from the last 6 hours. It doesn't matter if they first came over LoRa or Bluetooth.
- **Success, one number:** 30 group messages sent while a phone was off: all 30 are on it within 30 s of linking up
  with one member, none twice.
- **Must do:** work by itself; let live messages and SOS go first; keep the order right; work with boards on or off.
- **Must never do:** use LoRa airtime; show a stranger which groups you are in; bring back a deleted or
  disappearing message; set off old alarms.
- **What the user sees:** the messages in their right place in the chat, each marked "Missed · from Sam's phone",
  and **one** quiet notification: "12 missed messages in Crew". Nothing new to tap.
- **Both phones must update.** Older apps ignore the new messages. No new firmware.
- **Done when:**
  - C1: Given B was off while A got 30 group messages, when they link up, then B has all 30 within 30 s, once each.
  - C2: Both missed different ones: after linking, both have all of them.
  - C3: A message that A heard over LoRa reaches B over Bluetooth, and a reply to it still finds it.
  - C4: C is linked only to B. What B just got from A reaches C too.
  - C5: Someone outside the group gets nothing and can't tell which groups the other phone is in.
  - C6: A message you deleted doesn't come back, and your phone doesn't pass it on.
  - C7: Messages with a disappearing timer are never passed on.
  - C8: A missed urgent message doesn't start the repeating alarm.
  - C9: During a sync, a live message or an SOS waits for at most one history message.
  - C10: Closing the app in between doesn't lose what it can pass on.
  - C11: Nothing older than 6 hours is passed on, also not through several phones.

### The pieces

| Component | Job | Must not |
|---|---|---|
| `lib/protocol/phone_message.dart` | Three new messages between phones | know chats |
| `lib/link/history_exchange.dart` | Who has what, per link; pace; limits | read message contents |
| `lib/link/phone_mesh_link.dart` | Send and hand over the new messages | relay them or give them to a board |
| `lib/chat/service/history.dart` | Decide what is kept, open what comes in | send over LoRa |
| `lib/storage/` | Table `recent`: the sealed messages of the last 6 h | keep anything longer |

Main path: link up → both say which groups they share, in code → each sends a list of what it has → the other sends
the rest, oldest first → `ChatService` opens each one, drops copies, puts it in place.

**Why keep the sealed message, and not send the text again?** The encryption covers who sent it (`src`) and its id.
Passing on the original keeps the existing checks working: copies are recognized, replies and polls find their
message, and "from another board" is still marked. The board's own inbox can't do this, because it only knows what
it heard itself.

**What is kept:** group texts, replies, urgent texts, polls, votes and poll results, your own included. **Not:** DMs
(couriers and the relay cache do those), positions, SOS, pins, timers, photos, anything with a disappearing timer, places (they have their
own catch-up), and reactions (they carry no time check, so an old one could undo a newer one).

**The new messages (contract change, PROTOCOL.md §7.3 and new §7.8).** They stay on one link. They are never relayed and
never cross to LoRa.

| kind | Name | Body |
|---|---|---|
| `0x04` | `HIST_ROOMS` | `nonce` (8), then per private group a 4-byte code, at most 20 |
| `0x05` | `HIST_HAVE` | the other phone's code for the group (4), `oldest_s` (2), then 3 bytes per message, at most 60 |
| `0x06` | `HIST_ITEM` | bits (1: bit 0 = came from a board), `age_s` (2), the sealed frame (13–200) |

- **Group code** = first 4 bytes of HMAC-SHA256(room key, "hist" ‖ sender's user_id ‖ receiver's user_id ‖ nonce). Only
  a member can recognize it, and it is different on every link.
- **Message code** = the lowest 3 bytes of `msg_id`, which is random and the same on both networks. With 60 against 60,
  the chance that a sync skips one message by accident is about 1 in 4,700.
- `oldest_s`: 0 if the list is complete, otherwise the age of the oldest one listed. Older ones aren't sent.
- `HIST_ITEM` can be 204 bytes, so the limit in `PhoneJoiner` goes from 201 to 204.

**Rules**

- Starts 1–3 s after both `HELLO`s. Again, at most once a minute per link, when this phone got something new from a sync (C4).
- At most 60 messages per group, 6 hours. `age_s` counts from when the first phone heard it and adds up along the way (C11).
- One history message at a time per link, and only when nothing else is waiting on it (C9).
- The list also names messages you deleted, or that came from someone you blocked, so they aren't sent again (C6).
- Accepted only after our own list went out on that link, at most 60 per group and visit, only if a shared group key
  opens it, only the kinds above, and only if `sent_at` is within 6 hours, or at most 5 minutes ahead.
- No ROOM_ACK for a history message.
- Leaving a group or wiping the app deletes its kept messages. Deleting a message deletes the kept copy.

| If this fails | User sees | Recovery |
|---|---|---|
| The phones part halfway | Some of the messages | The rest at the next link |
| Nobody near has it | "You may have missed messages" | Part D |
| A phone's clock is hours off | Its messages aren't synced | Set the clock |
| iPhone in a pocket doesn't link | Nothing until it is opened | Opens, links, syncs |

**What this doesn't protect against:** group messages aren't signed (DECISIONS #110), so a member could already make
one up in someone's name. History sync doesn't change that. A blocked person's messages stay hidden. Votes that
somebody cast before you blocked them can still be passed on, sealed, for up to 6 hours.

**Someone who just joined** gets the last 6 hours too (Timmy). The invite screen says so: "They can read the last 6 hours."

## Part D. "Get the last 5" over LoRa

For when no member is in Bluetooth range. It follows the Places catch-up, but is stricter, because everyone shares the channel.

- **What the user sees:** as soon as somebody is heard again after 10 min or more of silence, the chat shows "You may have
  missed messages · **Get the last 5**". Then "Asking…", then the messages, marked "Passed on by Sam", or "Nobody in range had more".
- **Success, one number:** 5 missed texts of 40 bytes, one hop, quiet channel: all 5 within 60 s of the tap, in 9 of 10 tries.

**Messages (contract change, PROTOCOL.md §3.6.3).** Inside the group's encryption. 13 and 14 are taken by Places.

| `sub` | Name | Body |
|---|---|---|
| 15 | `HIST_REQ` | `oldest_s` (2), then 3-byte message codes of the newest messages you have, at most 20 |
| 16 | `HIST_MSG` | `from_user` (4), `msg_id` (4), `sent_at` (4), text (1–130 B) |

**Rules**

- **Only on a tap**, at most once per 10 min and group.
- **Answer:** the newest 5 at most that aren't in the list, in any order (changed while building: two phones that start together then rarely send the same one, and the chat sorts them), from the kept messages of Part C. Text, replies and urgent
  texts only, all shown as plain text. No polls or votes.
- **One phone does the work:** wait a random 1–8 s, skip what somebody else sends, and the lower user id goes on, as in `place_sync.dart`.
- One message every 6 s. Wait while our own messages haven't left yet. Stop while an SOS is active.
- Per phone at most 20 answers per hour and group, and one request per person per 10 min.
- Texts over 130 bytes are cut and end with "…". That is what fits, also in the bridge envelope (152 bytes of plaintext).
- **Less certain than an original:** a board puts its own id on what it sends, so the text is sealed again by the phone that passes it on.
  A copy that came this way is never passed on again. If the original comes later over Bluetooth, it replaces the copy.
- No receipts and no alarms, one quiet notification, order by time, as in Part C.

**Cost, calculated, per hop**

| | SF7 (default) | SF9 |
|---|---|---|
| The question, 20 codes | 0.20 s | 0.62 s |
| One 40-byte text | 0.18 s | about 0.6 s |
| One 130-byte text | 0.31 s | 0.98 s |
| Question + 5 short texts | about 1.1 s | about 3.5 s |

- D1: The success case above.
- D2: Three members can answer: each message goes out once, in the normal case.
- D3: Nothing is asked or sent without a tap.
- D4: The same message over LoRa and then Bluetooth shows once, as the original.
- D5: In the simulator with 9 boards, one person each, 3 people asking in the same minute lower live text delivery by at most 1 point.
- D6: Works for a phone with no board, through somebody's bridge.

**Measured in the simulator** (every 10 min 3 people ask within the same minute, average over 6 to 8 layouts):

| Boards | Group texts | DM receipts |
|---|---|---|
| 9 (D5) | -0.1 points | -0.2 |
| 20 | -0.9 | -0.4 |
| 50 | -2.3 | -0.5 |

So with 50 boards close together it does cost something when people keep asking.

## Part E. Photos over Bluetooth (DMs only)

**Today:** pictures are 64x64 thumbnails (at most 900 bytes), in DMs, over LoRa only.

- **What it does:** when your friend's phone is linked directly, they get a real photo. Otherwise they get the small preview.
- **Success, one number:** 10 photos of about 100 KB between a linked Android and iPhone, apps open, 2 m apart: all 10 arrive whole, each within 30 s.
- **DMs only (Timmy).** Groups have no picture button (`thread_screen.dart`, `onAttach`), and that stays.

| Situation | What they get |
|---|---|
| Linked directly | Preview at once, then the full photo. Nothing goes over LoRa |
| Reached through other phones | Preview. The full photo follows if you link directly later |
| Only over LoRa, and your board works | The thumbnail, as today. The full photo follows if you link directly later |
| Your board is off and only a bridge reaches them | "Get closer to send a photo". Pictures don't cross the bridge |

**Rules**

- Made new at 1024 px on the longest side, WebP, about 100 KB, at most 300 KB. So hidden data like the GPS position is gone.
- Full photos only go over one direct link: never relayed, never over LoRa, not carried by couriers.
- Load by themselves from contacts. From anyone else: tap to load. Nothing loads from someone you blocked.
- One piece at a time per link, only when nothing else is waiting. Order: SOS and texts, then history sync, then photos.
- Sealed with a key of its own per photo, made from the DM key. Each piece is checked, and the whole photo at the end (hash).
- Kept encrypted with the chat. Goes away with the message, also when it disappears.
- If the link drops: "Waiting for Sam to be close", then it goes on with the missing pieces.

**Messages (contract change)**

| What | Where | Body |
|---|---|---|
| `IMG_OFFER`, `IMG_CHUNK`, `IMG_REQ` | also on phone links, and passed on by phones (§7.6 changes) | as today |
| `EXTENDED` sub 17 `PHOTO_INFO` | DM, sealed | `offer_msg_id` (4), `key_salt` (8), `size` (3), `hash` (16), width (2), height (2) |
| kind `0x07` `PHOTO_GET` | one link | `offer_msg_id` (4), first piece (2), bits for 32 pieces (4), MAC (8) |
| kind `0x08` `PHOTO_PIECE` | one link | `offer_msg_id` (4), index (2), sealed piece (up to 180 + 16) |

A 100 KB photo is about 570 pieces. Speed is an estimate (5 to 15 KB/s, so 7 to 20 s), to be measured in S9.

- E1: The success case above.
- E2: A text sent during a photo waits for at most one piece.
- E3: The link drops halfway, also with the app closed in between: it goes on with the missing pieces at the next link.
- E4: A friend two phones away gets the preview only, and phones in between never see a `PHOTO_PIECE`.
- E5: The received file has no position or other camera data in it.
- E6: No picture button in any group.
- E7: A photo from a stranger loads only after a tap, and one over 300 KB is refused.
- E8: Deleting the message, or its timer running out, deletes the photo.

## The build

**File map.** Nothing outside it without asking.

| Path | New/Change | Job |
|---|---|---|
| A: `app/lib/ui/screens/app_shell.dart`, `new_message_sheet.dart`, `sos_screen.dart`, `thread_screen.dart`, `chats_screen.dart`, `join_room_sheet.dart`, `share_location_sheet.dart`, `send_options_sheet.dart`, `settings_screen.dart`, `onboarding_screen.dart`, `tutorial_screen.dart`, `ui/widgets/sos_alert.dart`, `composer.dart` | change | Take the public chat out, "Message Sam" |
| A: `app/lib/chat/service/` (`receiving`, `rooms`, `locations`, `polls_and_pins`), `settings/app_settings.dart`, `notify/message_notifier.dart`, `app/lib/demo/` | change | Only SOS under the #mesh key; demo talks in #crew |
| B: `firmware/lorachat_fw/src/mesh_core/relay_cache.h`, `.cpp` | new | The cache, pure C++ |
| B: `mesh_node.h`, `mesh_node.cpp`, `version.h`, `lorachat_fw.ino` | change | Hook it in, 0.8.0, counters in `stats` |
| B: `firmware/tests/relay_cache_test.cpp`, `tools/sim/main.cpp`, `.github/workflows/test.yml` | new/change | B1 to B5, limits in the simulator |
| D: `app/lib/protocol/hist_payloads.dart`, `app/lib/chat/service/history_lora.dart` | new | Codecs; ask and answer |
| D: `app/lib/protocol/ext_payloads.dart`, `ui/screens/thread_screen.dart` | change | Hook it in; the "Get the last 5" line |
| E: `app/lib/link/photo_exchange.dart`, `app/lib/protocol/photo_payloads.dart`, `app/lib/media/photo_encoder.dart` | new | Pieces, codecs, 1024 px WebP |
| E: `app/lib/chat/service/images.dart`, `chat/models/image.dart`, `media/image_transfer.dart`, `link/phone_mesh_link.dart`, `storage/` | change | Previews on phone links, photo state, table `photos` |
| E: `app/lib/chat/models/photo.dart`, `chat/service/photos.dart`, `chat/store/photos.dart`, `ui/widgets/full_photo.dart` | new | What is known about a photo; when to fetch; save and read; show it |
| E: `ui/widgets/thumbnail_bubble.dart`, `ui/screens/thumbnail_sheet.dart`, `phone_mode_help_screen.dart` | change | Progress, "Waiting for Sam", help |
| `protocol/PROTOCOL.md`, `vectors.json`, `tools/gen_vectors.py` | change | §3.8, §7.6, §3.6.2, §3.6.3, §5.2, §6.4, §7.3, §7.4, §7.8, vectors first |
| `app/lib/protocol/phone_message.dart` | change | Codecs, 204-byte limit |
| `app/lib/crypto/mesh_crypto.dart` | change | The group code |
| `app/lib/link/history_exchange.dart` | new | See above |
| `app/lib/link/phone_mesh_link.dart`, `switchable_node_link.dart` | change | Hook it in; low-priority writes |
| `app/lib/chat/service/history.dart` | new | Keep, open, hand over |
| `app/lib/chat/chat_service.dart`, `service/receiving.dart`, `service/rooms.dart` | change | Hook it in |
| `app/lib/chat/chat_store.dart`, `models/message.dart` | change | Insert by time; "from Sam's phone" (in `extra`) |
| `app/lib/chat/models/kept_frame.dart`, `app/lib/chat/store/recent.dart` | new | One kept message; the last 60 per group |
| `app/lib/storage/chat_repository.dart`, `sqlite_chat_repository.dart` | change | Table `recent`, version 11 |
| `app/lib/notify/message_notifier.dart`, `ui/widgets/message_bubble.dart`, `ui/screens/how_it_works_screen.dart` | change | One notification, label, help |
| `README.md`, `docs/` | change/new | Decisions (one per part), status, feature map, `PLAN.md` (public room), `PHASE_HISTORY.md` |

**Watch out for, from the code**

- `addMessage` puts a message at the end; the right order only comes after a restart. History needs an insert by time.
- `addMessage` also raises one event per message. History needs one for the whole batch, or 30 messages buzz 30 times.
- A room message normally triggers a ROOM_ACK (`confirm`). It must be off here.
- `_onSos` only accepts a public SOS in the #mesh conversation, so that conversation has to stay in the store (Part A).
- `PhoneMeshLink._write` is one queue in order. It needs a "nothing else is waiting" check for C9.

**Types and signatures.**

```dart
class HistRooms extends PhoneMessage { final Uint8List nonce; final List<int> codes; }
class HistHave  extends PhoneMessage { final int room; final int oldestS; final List<int> ids; }
class HistItem  extends PhoneMessage { final bool fromBoard; final int ageS; final Uint8List frame; }

typedef KeptFrame = ({String room, int msgId, bool fromBoard, DateTime heardAt, Uint8List frame});

class HistoryExchange {
  HistoryExchange({required int userId, required DateTime Function() now,
      required Map<String, Uint8List> Function() roomKeys,
      required List<KeptFrame> Function(String room) kept,
      required Set<int> Function(String room) known,   // kept, deleted and blocked
      required Future<bool> Function(int user, PhoneMessage m) sendWhenIdle,
      required Future<bool> Function(String room, HistItem i, int fromUser) onItem});
  void onLinked(int user);
  void onMessage(int user, PhoneMessage m);
  void onClosed(int user);
}
```

**Tests.** They run in GitHub Actions.

| Test file | Proves | Kind |
|---|---|---|
| `app/test/protocol/vectors_test.dart` | Codecs and the group code match the vectors | golden |
| `app/test/chat/history_sync_test.dart` | C1 to C8, C11 with up to three simulated phones | unit |
| `app/test/link/history_exchange_test.dart` | C9, limits, junk from a stranger | unit |
| `app/test/storage/persistence_test.dart` | C10, opening a version 10 database | unit |
| `app/test/ui/history_flow_test.dart` | Order, label, one notification | UI |
| `app/test/chat/no_public_chat_test.dart`, `app/test/ui/app_flow_test.dart` | A1 to A5 | unit, UI |
| `firmware/tests/relay_cache_test.cpp` | B2, B3, B5, limits, full cache | unit |
| `app/test/chat/history_lora_test.dart` | D1 to D4, D6 | unit |
| `tools/sim` | B1, B4, D5 | sim |
| `app/test/link/photo_exchange_test.dart` | E2, E3, E4, E7 | unit |
| `app/test/chat/photo_dm_test.dart`, `app/test/ui/photo_flow_test.dart` | E3, E6, E8 | unit, UI |
| Timmy's phones | E1, E5 | by hand |

**Choices**

| # | Choice | Decision |
|---|---|---|
| U1 | Someone who just joined gets the last 6 hours | **Timmy, 2026-12-30: yes** |
| U2 | Public chat | **Timmy, 2026-12-30: remove it. The SOS is the only public feature** |
| U3 | Leave disappearing messages out | **Timmy, 2026-12-30: yes** |
| U4 | The LoRa part | **Timmy, 2026-12-30: in the same build** |
| U5 | Relay cache | **Timmy, 2026-12-30: add it** |
| U6 | Groups without a password | *default:* no new ones. Old ones keep working |
| U7 | Old public messages on the phone | *default:* deleted at the update, SOS kept |
| U8 | Relay cache: 20 DMs, 30 min | *default:* from the November plan. The simulator checks it |
| U9 | Asking over LoRa | *default:* only on a tap |
| U10 | Build on | *default:* `main`, after Places is merged. Both change `chat_service.dart` |
| U11 | Photos in groups | **Timmy, 2026-12-30: no. DMs only** |
| U12 | Loading a full photo | *default:* by itself from contacts, tap for others |
| U13 | Photo size | *default:* 1024 px, about 100 KB, at most 300 KB |

**Slices.** One pull request each, on top of the one before.

- [x] **S1a: no public chat on the screens.** A1 (screens), A3. Split from S1, which was over the size limit.
- [x] **S1b: the chat code refuses and ignores it.** A1, A2, A4, A5, demo. The tests moved to a group first, in their own pull request.
- [x] **S1c: what is left of it on the screens.** The "Public SOS" label, settings, passwords for new groups; then, in its own pull request, the public variants of the share and send sheets.
- [x] **S2: relay cache.** Firmware 0.8.0 and simulator. B1 to B4 in tests and simulator; three real boards still to do. B5 follows from no wire change, to be checked on boards.
- [x] **S3a: formats for C and D.** Protocol text, vectors and codecs.
- [x] **S3b: formats for E (photos).** The same.
- [x] **S4: keep.** Table `recent`, what goes in and out. C7, C10.
- [x] **S5: two phones.** The exchange, opening, no copies. C1, C2, C3, C5, C6, C11.
- [x] **S6: what you see.** Order, label, one notification, urgent. C8.
- [x] **S7: onward and limits.** Third phone, pace, junk. C4, C9.
- [x] **S8a: over LoRa.** Asking and answering. D1 to D4, D6.
- [x] **S8b: over LoRa, on the screen and in the simulator.** The line in the chat, D5.
- [x] **S9: photos, previews.** Previews over Bluetooth. E4, E6. The speed is measured with the first full photos (S10), not in a test of its own.
- [x] **S10: photos, full size.** E1 to E3, E5, E7, E8. Four pull requests: link, database, chat, screens. The real speed (E1) is for Timmy's phones.
- [x] **S11: help page, docs, `PHASE_HISTORY.md`.**

**Risk:** Bluetooth mode has never run on real phones, and Parts C and E sit on top of it. A fault there will be harder to find with all of this
added. Running tests 1 to 6 of `docs/PHASE_BLUETOOTH.md` before S5 avoids that. S1 and S2 don't depend on it.

**Timmy's phone test (short version)**

1. **SOS:** no public chat anywhere. Send an SOS from A: B alarms, and "Message" opens a DM to A. "I'm safe" ends it.
2. **History:** two phones in one group. Bluetooth off on B. Send 10 messages from A, one urgent, then delete one on A. Bluetooth on: within
   30 s B shows 9, in order, with one notification and no alarm.

For tests 3 and 4 the phones must be out of Bluetooth range of each other (100 m or more, or different buildings), but in LoRa range. Close
together they simply use Bluetooth, and the test proves nothing.

3. **Relay cache (3 boards on 0.8.0, board C between A and B):** board B off. A sends B a DM and waits until it says "failed". Board A off,
   then board B on: the DM arrives through C within 2 minutes. Board A on: it changes to "delivered".
4. **LoRa:** board B off for the whole time A sends 5 group messages. Board B on, wait 1 minute, open the group on B, tap "Get the last 5": all 5
   come, marked "Passed on by A".
