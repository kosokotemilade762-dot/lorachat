# Places: marks on the map that the whole group sees

Status: approved · Approved by: Timmy (chat, 2026-12-30) · Date: 2026-12-30

Rows marked *default* were filled in by the agent and are Timmy's to change.

## Part 1. The plain-language page

- **Problem:** somebody finds the bathrooms, and everyone else still has to ask where they are.
- **What it does:** hold a spot on the map, pick what it is, and everyone in the group sees it there. A
  meet-up also has a time, alerts the group, and reminds everyone 10 minutes before.
- **Success, one number:** 20 places marked with two phones in range: at least 19 show on the other phone
  within 60 s.
- **Must do:** stay until somebody deletes them; let anyone in the group delete any of them, and put them
  back; reach people who were away; let text go first.
- **Must never do:** work in #mesh (strangers could fill the map); show a place outside its group; bring a
  deleted place back because an old copy was heard.
- **What the user sees:** an icon for each kind on the map and the radar. Tapped: what, which group, who
  marked it, how far, **Find** and **Remove**. "Places" lists them all, and what was removed lately. In the
  chat: "Sam marked Bathroom on the map". With no board: "Saved on your phone. The others get it when you're
  connected."
- **Everyone must update.** Older apps ignore places.
- **Done when:**
  - A1: Given two people in a group, when one marks a place, then it shows on the other's map with its kind,
    name and who marked it. Not in #mesh, and not for people outside the group.
  - A2: Anyone in the group can remove it. It goes on every phone, and anyone can put it back.
  - A3: When two people change the same place, both phones end up with the newest change, in any order.
  - A4: Places and removals survive closing the app.
  - A5: Someone who was away, or joined later, gets what they missed, removals included, by itself.
  - A6: Marked with no board: it is on your map at once, and reaches the others later.
  - A7: A meet-up shows its time, alerts the group once, and reminds everyone 10 minutes before. Muted chats
    stay quiet. Removing it stops the reminder.
  - A8: Find leads to a place like it does to a person.
  - A9: 30 places per group at most.

## Part 2. The pieces

| Component | Job | Must not |
|---|---|---|
| `lib/protocol/place_payloads.dart` | Pack and read `PLACE` and `PLACES_REQ` | import Flutter |
| `lib/chat/models/place.dart` | One place, and which of two versions wins | know the wire format of frames |
| `lib/chat/store/places.dart` | Keep them with their group, limits | send |
| `lib/chat/service/places.dart` | Mark, remove, put back, receive, catch up | know widgets |
| `lib/chat/service/place_sync.dart` | Ask for and send what somebody missed | know widgets |
| `lib/ui/screens/add_place_sheet.dart`, `places_sheet.dart` | Marking; details and the list | build frames |
| `lib/notify/` | Meet-up alert and reminder | |

Main path: hold the map → `showAddPlaceSheet` → `ChatService.markPlace` → `ChatStore.applyPlace` (your map)
→ `PLACE` over LoRa or Bluetooth, twice → their `ChatService._onPlace` → their `ChatStore.applyPlace`.

**Which version wins.** Every change has its time (`at`) and who made it (`by`). The later `at` wins; at the
same second the higher `by`. So all phones end up the same, in whatever order they hear things. A change is
always dated after the version it replaces. Dated over 5 minutes ahead of our clock: ignored.

**Catching up.** A phone sends the group a short list of the versions it has (3 bytes each). Whoever has
something that isn't in it sends that, after a random wait, unless somebody else just did. A removal is a
version too, so it travels the same way.

| If this fails | User sees | Recovery |
|---|---|---|
| Both copies are lost | Nothing | The next catch-up |
| No board | "Saved on your phone" | The catch-up after connecting |
| Somebody was away longer than the last 15 removals | A removed place is back | Remove it again |

## Part 3. The build

**File map.**

| Path | New/Change | Job |
|---|---|---|
| `protocol/PROTOCOL.md`, `vectors.json`, `tools/gen_vectors.py` | change | §3.6.3, §3.6.5, new vectors, first |
| `app/lib/protocol/place_payloads.dart` | new | Codecs |
| `app/lib/protocol/payloads.dart`, `ext_payloads.dart` | change | Hook them in |
| `app/lib/chat/models/place.dart`, `store/places.dart`, `service/places.dart`, `service/place_sync.dart` | new | See above |
| `app/lib/chat/models/conversation.dart`, `models.dart`, `chat_store.dart`, `chat_service.dart`, `service/polls_and_pins.dart` | change | Saved with the group; hook it in |
| `app/lib/ui/screens/add_place_sheet.dart`, `places_sheet.dart` | new | Screens |
| `app/lib/ui/screens/map_screen.dart`, `find_screen.dart`, `how_it_works_screen.dart`, `ui/widgets/location_marks.dart`, `radar_view.dart`, `theme/app_icons.dart`, `phosphor.dart` | change | Show them, Find, help |
| `app/lib/notify/message_notifier.dart`, `notification_sink.dart` | change | Alert, reminder |
| `docs/` | change/new | Decisions, status, feature map, `PHASE_PLACES.md` |

No firmware change, no new dependency, no new database table.

**Tests.**

| Test file | Proves | Kind |
|---|---|---|
| `app/test/protocol/vectors_test.dart` | The codecs match the vectors | golden |
| `app/test/chat/places_test.dart` | A1 to A4, A6, A9 | unit |
| `app/test/chat/places_sync_test.dart` | A5, A6 with simulated phones and boards | unit |
| `app/test/ui/places_flow_test.dart` | Marking, removing, putting back, Find (A8) | UI |
| `app/test/chat/meet_up_test.dart` | A7 | unit |

**Choices.**

| # | Choice | Decision |
|---|---|---|
| U1 | New messages in the group's format (`PLACE`, `PLACES_REQ`) | **Timmy: yes** (everyone updates) |
| U2 | How long places stay | **Timmy: until somebody deletes them** |
| U3 | Who may delete | **Timmy: anyone in the group**, with undo |
| U4 | Meet-ups with a time and an alert | **Timmy: yes** |
| U5 | Kinds: bathroom, water, food, parking, meet-up, first aid, exit, something else | *default* |
| U6 | Reminder 10 minutes before | *default* |
| U7 | 30 places per group, names up to 24 bytes | *default* |

**Slices.** One pull request each, on top of the one before. CodeRabbit on each (Timmy, 2026-12-30).

- [x] **S1: the message format.** Protocol text, vectors, codecs.
- [x] **S2: chat.** Mark, remove, put back, save. A1 to A4, A9.
- [x] **S3: the map.** Marking, details, the list.
- [x] **S4: catching up.** A5, A6.
- [x] **S5: meet-ups.** A7.
- [x] **S6: Find, radar, help and docs.** A8.

**Not in this design:** places in private chats, moving or renaming a place (remove it and mark it again),
drawing lines or areas.
