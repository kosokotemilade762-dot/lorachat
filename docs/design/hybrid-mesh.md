# Hybrid mesh: Bluetooth and LoRa as one network

Status: approved · Approved by: Timmy ("Go", to U1 to U3) · Date: 2026-12-27

Builds on `bluetooth-phone-mesh.md` (S1 to S4) and reverses one of its rules: "never pass Bluetooth
traffic to LoRa". Rows marked *default* were filled in by the agent and are Timmy's to change.

## Part 1. The plain-language page

- **Problem:** without a working board you can only reach phones within Bluetooth range, even when
  someone next to you has a board that reaches the whole festival.
- **What it does:** a phone with a working board carries messages between nearby phones and the LoRa
  mesh, by itself. Groups see each other on the map without filling the radio channel.
- **Success, one number:** 50 DMs each way between a phone with no board and a far board, through a
  third person: at least 48 show "delivered" within 30 s, and none shows twice.
- **Must do:** keep DMs unreadable for the person in the middle; keep the board first; let text go
  before location; work with today's firmware.
- **Must never do:** put a location from a private chat in a list; let a list start or end a share
  or an SOS; carry photos over the bridge; loop a message between the networks.
- **What the user sees:** Bluetooth mode says "3 phones nearby · LoRa through Sam". With no bridge it
  says "3 phones nearby" as now. A DM a friend is carrying says "Carried by 2 phones". A pin that came
  from a list says "via Sam". Settings gets "Help nearby phones reach LoRa".
- **Everyone must update.** Older apps ignore the new frames: they miss bridged messages and lists.
- **Done when:**
  - A1: Given 1 (no board), 2 (board) and 3 (far board), when 1 sends 3 a DM, then 3 shows it once, 1
    shows "delivered", and 2 shows nothing.
  - A2: 3's reply reaches 1 the same way.
  - A3: A group message and an SOS from 1 reach 3, and 3's reach 1. An SOS note always fits.
  - A4: With two bridges near 1, one message normally crosses LoRa once, and is never shown twice.
  - A5: Nothing goes back to the network it came from, also with two bridges and four phones in a ring.
  - A6: With the switch off, a phone passes nothing between the networks.
  - A7: With 10 people in one group on 3 boards, each board sends one list per 2 minutes at most, and
    text delivery in the simulator drops by at most 1 point against no location.
  - A8: A DM location never appears in a list. A list changes only live shares that already exist.
  - A9: "Find" gives a new position about every 20 s for 5 min, only from someone already sharing live
    with you, then stops.
  - A10: 1 is alone and writes a DM; 4 walks past and later meets 2; 3 gets it; the copies go away.

## Part 2. The pieces

| Component | Job | Must not |
|---|---|---|
| `lib/protocol/bridge_payload.dart` | Put a frame in the envelope and take it out | import Flutter |
| `lib/protocol/location_list.dart` | Pack and read a location list | import Flutter |
| `lib/link/mesh_bridge.dart` | Decide what crosses, wait, cancel, limit | read message contents or know chats |
| `lib/link/phone_mesh_link.dart` | Mark frames that need LoRa; hand passing frames to the bridge | send to a board itself |
| `lib/link/switchable_node_link.dart` | Own the bridge, and turn it off with the demo board | |
| `lib/chat/service/` | Open bridged frames, answer the way they came | forward others' frames |
| `lib/chat/service/location_lists.dart` | Build and apply lists | use DM locations |
| `lib/link/couriers.dart` | Carry sealed DMs | open them |

Main path: 1's `ChatService` → `PhoneMeshLink` (marked "needs LoRa") → 2's `PhoneMeshLink` →
`MeshBridge` waits, wraps → 2's board → LoRa → 3's board → 3's `ChatService` unwraps, shows, ACKs →
wrapped → LoRa → 2's `MeshBridge` → Bluetooth → 1.

**What the code does today, and why it matters**

- A board stamps its own id on whatever its phone sends, and the encryption covers that id. A frame
  passed on as it is could not be opened. So it travels in an envelope.
- A board gives its phone only frames for that board or for everyone. So envelopes go to everyone.
- A phone with a working board already sends its own messages on both networks. The bridge must leave
  those alone, or they would cross twice. So the sender marks what needs LoRa.

**The envelope (contract change, PROTOCOL.md §3.10).** Frame type **10**, `BRIDGED`, `dst` = broadcast,
same `msg_id`:

| Offset | Size | Field |
|---|---|---|
| 0 | 1 | bit 7: inner `src` is a board, not a phone; bits 6–4: 0; bits 3–0: inner type |
| 1 | 2 | inner `src` |
| 3 | 2 | inner `dst` |
| 5 | 0–182 | inner payload, untouched |

It costs 5 bytes. `flags` bit 0 of a phone frame means "needs LoRa". It is outside the encryption
and the relays keep it.

**Limits that follow.** SOS notes 67 → **62** bytes. Replies 140 → **135** bytes. A signed ANNOUNCE
fits (150 of 182 bytes). S3 checks polls and profiles: one that is too long for the envelope stays on
Bluetooth, and the app says so before sending.

**The list (contract change, §3.11).** Frame type **11**, `LOC_LIST`: `room_tag` (2), `nonce` (12),
then sealed with the room key: builder's `user_id` (4), `sent_at` (4), start point (8), and per person
`user_id` (4), offset (3: 12 bits each way, steps of 180 × 10⁻⁷ degrees: 2 m and ±4 km north-south, less east-west), age (1, in 5 s steps). At most
16 people per list. Boards already send unknown types after text.

**Rules of the bridge**

- Crosses to LoRa: marked ANNOUNCE, ROOM_MSG, DM, DM_ACK. Not pictures, ROOM_ACK or PING.
- Crosses to Bluetooth: the same types plus envelopes and lists, only if a marked frame was heard in
  the last 15 min.
- Waits a random 0.3–3 s (a DM 0.3–2 s, a DM_ACK 0–0.3 s). Cancels if it hears the same envelope over LoRa.
- Remembers the last 512 frames that crossed, either way, and never sends one back.
- At most a burst of 8 and then 1 per 5 s to LoRa, an SOS included.

**Rules of the lists**

- Only for group chats, only by a member, only people heard over Bluetooth in the last 2 min.
- At most every 2 min, if someone moved 25 m or 5 min have passed. Sent once.
- Hops: the most that any board heard in the last 15 min needed. 3 if none was heard.
- With several bridges in one spot, one that just heard a list with the same people skips its turn.
- A list only updates live shares that already exist and are older. It never starts or ends one and
  never touches an SOS. That limits what a faked entry can do to moving a pin that says "via Sam".
- Live locations in DMs, and in a group whose bridge is no member, are marked "needs LoRa" at most
  every 5 min.

| If this fails | User sees | Recovery |
|---|---|---|
| The bridge walks away or its app closes | "LoRa through Sam" goes away | Another bridge, or a courier |
| LoRa loses the envelope | DM waits | The normal DM retries cross again |
| A list is lost | The pin shows its age | The next list |
| The courier never meets anyone | "Carried by 1 phone" | Dropped after 24 h, DM shows "failed" |

## Part 3. The build

**File map.** Nothing outside it without asking.

| Path | New/Change | Job |
|---|---|---|
| `protocol/PROTOCOL.md`, `protocol/vectors.json`, `tools/gen_vectors.py` | change | §2.2, §3.10, §3.11, §7; new vectors, written first |
| `app/lib/protocol/bridge_payload.dart`, `location_list.dart` | new | Codecs |
| `app/lib/protocol/frame.dart`, `payloads.dart`, `ext_payloads.dart` | change | Types, limits, the Find request |
| `app/lib/link/mesh_bridge.dart` | new | The bridge |
| `app/lib/link/phone_mesh_link.dart`, `switchable_node_link.dart`, `node_link.dart` | change | Mark, hand over, wire up |
| `app/lib/chat/chat_service.dart`, `service/receiving.dart`, `announcing.dart`, `locations.dart` | change | Unwrap, answer the same way |
| `app/lib/chat/service/location_lists.dart`, `app/lib/link/couriers.dart` | new | Lists; carried DMs |
| `app/lib/chat/chat_store.dart`, `models/` | change | "via", "carried by" |
| `app/lib/location/location_service.dart` | change | Movement rule, Find |
| `app/lib/storage/sqlite_chat_repository.dart`, `chat_repository.dart` | change | Table `carried` (schema upgrade) |
| `app/lib/settings/app_settings.dart` and the settings, status bar, map and help widgets | change | Switch and wording |
| `firmware/tests/` | change | Boards relay types 10 and 11, after text |
| `tools/sim/main.cpp`, `.github/workflows/test.yml` | change | Lists and guests in the simulator, limit for A7 |
| `docs/DECISIONS.md`, `STATUS.md`, `FEATURE_MAP.md`, `GLOSSARY.md`, `PHASE_HYBRID.md` | change/new | Records and Timmy's test steps |

No firmware change and no new dependency.

**Types and signatures.**

```dart
class BridgedPayload {
  const BridgedPayload({required this.type, required this.src, required this.dst,
      required this.fromBoard, required this.payload});
  static BridgedPayload? wrap(Frame inner, {required bool fromBoard}); // null: doesn't fit
  static BridgedPayload decode(Uint8List b); // throws PayloadFormatException
  Uint8List encode();
  Frame unwrap(Frame outer);
}

class MeshBridge {
  MeshBridge({required NodeLink board, required PhoneMeshLink phones, required int userId,
      required DateTime Function() now, Random? random});
  bool enabled;
  int get guests;
  void onPhoneFrame(Frame f);   // passing by on Bluetooth
  void onBoardFrame(Frame f);   // heard over LoRa
  void dispose();
}

class LocationList {
  const LocationList({required this.builder, required this.sentAt, required this.entries});
  final List<({int user, GeoPoint point, int ageS})> entries;
}
```

**Call path.**

```
PhoneMeshLink._onFrame
  → MeshBridge.onPhoneFrame        // marked, not seen, wait, limit
    → BridgedPayload.wrap → BleNodeLink.submit         // IO: board
ChatService._onFrame (type 10)
  → BridgedPayload.unwrap → _onDm / _onRoomMsg / _onAnnounce
    → _sendAck → wrapped, back over LoRa
```

**Tests.** Each slice brings its own. They run in GitHub Actions; this workspace can't run Flutter.

| Test file | Proves | Kind |
|---|---|---|
| `app/test/protocol/vectors_test.dart` | Envelope and list codecs match the vectors | golden |
| `app/test/link/mesh_bridge_test.dart` | A4, A5, A6 | unit |
| `app/test/chat/hybrid_mesh_test.dart` | A1, A2, A3 with three simulated phones and two boards | unit |
| `app/test/chat/location_list_test.dart` | A8, and the list part of A7 | unit |
| `app/test/chat/find_request_test.dart` | A9 | unit |
| `app/test/chat/courier_test.dart`, `storage/persistence_test.dart` | A10, and opening an older database | unit |
| `app/test/ui/hybrid_flow_test.dart` | Status text, switch, "via", "carried by" | UI |
| `firmware/tests/` | Boards treat types 10 and 11 as planned | unit |
| `tools/sim` | A7 | sim |

**Uncertain choices.**

| # | Choice | Option A | Option B | Recommendation | Decision |
|---|---|---|---|---|---|
| U1 | Change the message format (types 10 and 11, flag bit 0, SOS note 62, replies 135) | Yes, everyone updates | No bridge possible | A | **Timmy, 2026-12-27: A** |
| U2 | "Help nearby phones reach LoRa" | On, with a switch | Off until asked | A | **Timmy, 2026-12-27: A** |
| U3 | Couriers in this build | Yes, as the last slice; one new database table | Later | A | **Timmy, 2026-12-27: A** |
| U4 | Where envelopes go | To every board | To the last known board, then every board | A: also works when people move, and needs no routing table. Costs about 1 extra relay per DM with 3 boards; the simulator checks it | *default:* A |
| U5 | Who may build a location list | Group members; never for private chats | | | **Timmy, 2026-12-27: yes** |
| U6 | When to stop | Build S1 to S7, then CodeRabbit, then his phone test | Stop after each slice | | **Timmy, 2026-12-27: A** |

**Slices.** All on the branch `hybrid-mesh`, one commit series per slice, no pull request until S7 is
done. After each: tests green in Actions, `verify-change` table saved.

- [x] **S1: one DM across.** Protocol text, vectors, envelope codec, the bridge in one direction. 1's DM shows on 3's simulated phone.
- [x] **S2: the way back.** ACKs, replies, announces, "LoRa through Sam". A1, A2.
- [x] **S3: groups, SOS and safety.** Two bridges, loops, limits, the switch, note and reply lengths. A3 to A6.
- [x] **S4: location lists.** Movement rule, hops, "via Sam", simulator limit. A7, A8.
- [x] **S5: Find on request.** A9.
- [x] **S6: couriers**, with drop-off at any bridge. A10.
- [x] **S7: help page, demo mode, docs, Timmy's test steps.**
- [ ] **Review.** `review-change` and `pre-ship-security-audit` first, then CodeRabbit on pull requests
  of at most 800 lines, one per slice. Fix the findings, run everything again. Nothing is merged
  without Timmy.

**Risks**

- S1 to S4 of Bluetooth mode have never run on real phones. If plain Bluetooth has a fault, the bridge
  inherits it, and it will be harder to find.
- A bridge in a pocket depends on the phone keeping the app alive. iPhones are the weak point.
- CodeRabbit's included reviews ran into a rate limit on Dec 22 to 25. The review step may take hours.

**What came out differently while building**

- Couriers live in `lib/link/couriers.dart`, next to the bridge, because they only see sealed frames. A
  DM is carried by up to 4 phones (every phone linked to its sender) instead of 3.
- An SOS uses the same wait and limit as other room messages. It repeats every 60 s, and skipping the
  limit would let one phone nearby fill the channel with faked SOS frames.
- Two bridges in one spot send the same message twice about one time in four. It shows once.
- A list covers phones linked directly to its builder, not those behind another phone.
- A poll too long for the envelope is refused in Bluetooth mode, instead of staying nearby.
- The tests of S3, S5 are in `hybrid_mesh_test.dart` and `location_list_test.dart`, not in files of their own.
- The demo board doesn't show any of this: it is a fake board with nobody nearby. The help page does.

**Not in this design:** history sync, "getting warmer", photos over the bridge, any change to boards.
