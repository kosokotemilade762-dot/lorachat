# LoRaChat — Project Plan

Status: **DRAFT — awaiting owner approval.** Once approved, this file is the source of truth.
Changes after approval are made only with the owner's agreement and logged in `docs/DECISIONS.md`.

---

## 1. Goal and scope

An off-grid text messenger inspired by BitChat. Phones talk over BLE to a personal LoRa node;
nodes relay packets to each other in a flood mesh. No accounts and no servers of ours. ~~No internet.~~ Since
2027-01-01 messages also use the internet when there is any (owner, DECISIONS #135).

**v1 must do**
- ~~Public room `#mesh` that everyone in range sees.~~ Removed 2026-12-30 at the owner's request (DECISIONS
  #123, #125): the only public feature is the SOS, which still travels under the `#mesh` key.
- Password-protected rooms.
- End-to-end encrypted direct messages (DMs) with delivery acknowledgement.
- Nicknames, contact list, and key-fingerprint verification by QR code.
- Replies (quoting a message), iMessage-style reactions, and message notifications with
  inline reply (added 2026-11-16 as Phase 6b, DECISIONS #46–#50).
- Map with GPS location sharing (one-off pin or live), a Find compass that points to a
  person, and an SOS button that alerts everyone in range (added 2026-12-06 as Phase 6c,
  DECISIONS #55–#61).
- Nodes relay for each other, including nodes with no phone attached (repeaters).
- Android app; firmware for ESP32-C3 + E220-900T22D.

**Not in v1** (could be added later)
- iOS build (planned, after Android is solid).
- Messages longer than one packet (no fragmentation; text is capped, see §4.4).
- Voice, files. (Pictures came later, in DMs: thumbnails over LoRa, #67, and full photos over Bluetooth, #133.)
- Forward secrecy (see §7.5).
- ~~Internet bridging.~~ Added 2027-01-01 (`docs/design/internet-bridge.md`, DECISIONS #135).

## 2. Architecture

```
 [Phone A: Flutter app]                         [Phone B: Flutter app]
   | all crypto, UI, storage                      |
   | BLE (GATT)                                   | BLE (GATT)
 [Node A: ESP32-C3 + E220] ~~LoRa~~ [Repeater] ~~LoRa~~ [Node B]
     relays opaque packets           (no phone)
```

- **App:** owns the user's identity keys and does all encryption and decryption. It stores
  history and builds the payloads.
- **Node:** a dumb, reliable radio bridge. It adds the routing header, deduplicates, relays,
  and forwards anything for its phone over BLE. It never sees plaintext DMs or room passwords.
- **mesh_core:** pure C++ with no Arduino calls. Radio, clock, and random numbers are injected
  through small interfaces. The same code runs on the board, in Linux unit tests, and in the
  20-node simulator (`tools/sim`).

One phone connects to one node at a time. A node with no phone still relays.

## 3. Hardware and radio (fixed facts)

| Item | Value |
|---|---|
| MCU | ESP32-C3 SuperMini, Arduino core esp32 **2.0.x**, FQBN `esp32:esp32:esp32c3:CDCOnBoot=cdc` |
| Radio | Ebyte E220-900T22D on `Serial1.begin(9600, SERIAL_8N1, 5, 4)` |
| Pins | GPIO4 = C3 TX → E220 RXD; GPIO5 = C3 RX ← E220 TXD; GPIO3 = AUX (HIGH = ready); GPIO6 = M0; GPIO7 = M1 |
| Avoid | GPIO2, GPIO8, GPIO9, GPIO20/21 |
| E220 config | `C0 00 06 00 00 62 00 41 93` |
| Node ID | last 2 bytes of the C3 MAC |

Decoded config, for reference. Config mode is M0 = M1 = HIGH; normal mode is M0 = M1 = LOW.
- ADDH/ADDL = `00 00`.
- REG0 `0x62`: UART 9600 8N1, air rate 2.4 kbps.
- REG1 `0x00`: 200-byte sub-packet, 22 dBm.
- REG2 `0x41`: channel 65 = 915.125 MHz.
- REG3 `0x93`: RSSI byte appended, transparent mode, **LBT on** (owner-approved, DECISIONS #53), WOR 2000 ms (unused).

Radio rules the design depends on:
- **≤ 200 bytes per packet.** The module has no framing and no ACK. In transparent mode, a
  received packet comes out of the UART as one burst followed by **one RSSI byte**
  (dBm = −(256 − value)).
- About **300 bytes/s of shared airtime** for the whole mesh. A full packet holds the channel
  for roughly 0.7–1 s. Airtime is the scarcest resource, so every byte counts.
- Always wait for **AUX HIGH** before writing to the UART or changing M0/M1.
- Listen-before-talk is off in the module, so the firmware does a random backoff (§5).

## 4. LoRa wire protocol (summary; full spec goes in `protocol/PROTOCOL.md`)

All multi-byte integers are big-endian.

### 4.1 Frame (what goes over the air)

| Offset | Size | Field |
|---|---|---|
| 0 | 1 | `ver` (high 4 bits, = 1) / `type` (low 4 bits) |
| 1 | 1 | `ttl` (high 4 bits, max 7) / `flags` (low 4 bits, reserved = 0) |
| 2 | 2 | `src` node ID (original sender; relays don't change it) |
| 4 | 2 | `dst` node ID (`0xFFFF` = broadcast) |
| 6 | 4 | `msg_id` (random, chosen by the originator) |
| 10 | 1 | `len` = payload length |
| 11 | len | payload (opaque to the node, except for `ANNOUNCE`) |
| 11+len | 2 | CRC-16/CCITT-FALSE over bytes 0 … 10+len |

The overhead is 13 bytes, so the maximum payload is **187 bytes**.
The receiver finds frame boundaries using the UART idle gap, then the `len` field, then the CRC.
It strips the trailing RSSI byte first. Bad CRC → drop.

### 4.2 Packet types

| type | Name | dst | Payload |
|---|---|---|---|
| 1 | `ANNOUNCE` | broadcast | nickname (≤ 16 B UTF-8) + user X25519 public key (32 B). Plaintext (public info). |
| 2 | `ROOM_MSG` | broadcast | `room_tag` (2 B) + nonce (12 B) + ciphertext + tag (16 B) |
| 3 | `DM` | recipient's node | `to_user` (4 B) + nonce (12 B) + ciphertext + tag (16 B) |
| 4 | `DM_ACK` | original sender's node | `to_user` (4 B) + acked `msg_id` (4 B) + 8-byte truncated MAC |
| 5 | `PING` | any | none. Used for range tests; the node answers it directly (debug builds). |

`user_id` = the first 4 bytes of SHA-256(user X25519 public key).
Inside the ciphertext, the plaintext is `sender user_id (4) + unix time (4) + UTF-8 text`.

### 4.3 Golden vectors

`protocol/vectors.json` lists frames as hex together with their decoded fields, plus invalid
frames (bad CRC, bad length, wrong version). The C++ codec and the Dart codec must both pass
every vector in CI.
These vectors cover framing only. Crypto test vectors live on the Dart side, because crypto
only happens in the app.

### 4.4 Size budget

The text limit is **140 UTF-8 bytes** for both room messages and DMs, and the app enforces it.
For a room message: 13 frame + 2 tag + 12 nonce + 16 MAC + 8 header-in-ciphertext = 51 bytes
of overhead, so 140 bytes of text gives 191 bytes total. That fits under 200.

## 5. Mesh behaviour (in mesh_core)

- **Managed flood.** When a node hears a new frame:
  - If `dst` is itself or broadcast, it delivers the frame to its phone (if one is connected).
  - If `dst` is not itself and `ttl > 0`, it decrements `ttl` and queues a rebroadcast.
- **Dedupe.** A ring buffer of the last 128 `(src, msg_id, CRC-16 of the payload)` entries.
  Duplicates are dropped and not relayed. The payload CRC lets a DM retry (same msg_id, fresh
  nonce, so a different payload) through, while relayed copies of one transmission are still
  dropped (DECISIONS #44, approved by the owner 2026-11-16).
- **Rebroadcast delay.** Random 200–1500 ms. If the node hears the same packet relayed twice
  while waiting, it cancels its own relay (counter-based suppression; tune the threshold in sim).
- **Channel access.** Before transmitting, wait for AUX HIGH, wait until nothing has been
  received for ≥ 50 ms, then add a random 0–300 ms backoff.
- **Default TTL** is 3 (configurable 1–7). The app asks for it; the node clamps it.
- **Airtime guard.** Each node limits its own originated traffic (≤ 1 packet per 2 s on
  average, token bucket). Relays are not limited, but the tx queue is capped at 16 packets
  (oldest relay is dropped first).
- **ANNOUNCE** is sent on BLE connect, then every 10 min ± 2 min of jitter. Nodes cache the
  latest announce per `src` so the app can request the peer list on connect.
- **Store-and-forward (Phase 7).** While no phone is connected, the node keeps up to 32 frames
  addressed to it (or to rooms) in RAM and delivers them when the phone reconnects.

## 6. BLE link (phone ↔ node)

- The node is a GATT peripheral named `LoRaChat-XXXX` (XXXX = node ID in hex). UUIDs and
  connection rules: PROTOCOL.md §4.0.
  It has one custom service with two characteristics:
  - `RX`: the phone writes to it (write-without-response).
  - `TX`: the node sends to the phone through it (notify).
- The phone requests MTU 247, so every BLE message fits in a single write or notification.
  One write = one BLE message, so no extra framing is needed.
- BLE message = `kind (1 B)` + body:
  - `SEND` (phone → node): type, dst, ttl, msg_id, payload. The node fills in `src`.
  - `RECV` (node → phone): the full frame plus RSSI.
  - `TX_DONE` (node → phone): the msg_id that was transmitted, or an error such as queue full.
  - `NODE_INFO` (node → phone): node ID, firmware version, default TTL, queue depth.
  - `PEERS` (node → phone): the cached announces.
  - `CONFIG` (phone → node): set TTL, or set the BLE passkey (Phase 7).
- One central at a time. The node keeps advertising only while no phone is connected.
- v1 (Phases 4–6) uses unauthenticated BLE. Data is already end-to-end encrypted, but anyone
  nearby could use your node to transmit. Phase 7 adds bonding with a 6-digit static passkey,
  which you set from the serial console or the app.

## 7. Security design

Rules: all crypto runs in the app, using the Dart `cryptography` package, and keys are stored
with `flutter_secure_storage`. Only standard primitives are used; no home-made crypto.

### 7.1 Identity
On first run the app generates an **X25519 key pair**. The private key never leaves secure
storage. The fingerprint is the SHA-256 of the public key, shown as hex groups and as a QR code.

### 7.2 Direct messages
- `shared = X25519(my_priv, their_pub)`
- `key = HKDF-SHA256(shared, salt = "lorachat-dm-v1", info = sorted(user_id_a, user_id_b))`
- Encryption is **ChaCha20-Poly1305** with a random 12-byte nonce. The associated data is the
  frame header bytes 0, 2–10, with ttl masked to 0 so relays don't break the MAC.
- Because both sides use static keys, only the real sender can produce a valid MAC. This gives
  implicit sender authentication.
- `DM_ACK` carries an 8-byte truncated HMAC-SHA256(key, "ack" ‖ msg_id), so acks can't be
  forged by third parties.
- The app retries up to 3 times (backoff 8 s, 20 s, 45 s) until it gets an ack. All retries
  reuse the same msg_id, so other nodes' dedupe works. Each retry uses a fresh nonce.

### 7.3 Rooms
- `key = Argon2id(password, salt = SHA-256("lorachat-room-v1:" + room_name))`. Parameters are
  tuned so this takes about 1 s on a mid-range phone, and run once per join.
- `room_tag` = the first 2 bytes of SHA-256(key). Receivers use it to pick which room key to
  try; a tag collision just means a failed decrypt, which is ignored.
- `#mesh` uses the empty password, so everyone can read it. Since DECISIONS #125 only the public SOS uses it.
- Encryption is ChaCha20-Poly1305 with a random nonce, the same as DMs.

### 7.4 Contacts and trust
Trust-on-first-use. Each contact has a "verified" badge after a QR fingerprint scan. If a known
nickname or node announces a different key, the app warns the user.

### 7.5 Known limitations (accepted for v1)
- **No forward secrecy.** If a phone's private key leaks, past DMs captured off the air can be
  decrypted. A Noise-style handshake costs several packets of airtime per session.
  This can be reconsidered after v1.
- **Room members can impersonate each other.** Anyone who knows a room password can write
  messages as any sender_id. Signatures (64 B) don't fit the budget.
- **Metadata is visible.** Node IDs, timing, packet type, and DM recipient user_id are not
  hidden.
- **Nicknames are not unique.** Only fingerprints identify people.
- **SOS can be faked.** It travels in #mesh, whose key everyone has, so anyone can send an SOS
  under any nickname. (Since #110 an SOS is signed, and one that can't be confirmed says so.)

## 8. App (Flutter, Android first)

- **Screens:**
  - Connect: scan, pick a node, connect.
  - Rooms list.
  - Room chat.
  - Contacts / peers.
  - DM chat.
  - Verify: show and scan a QR code.
  - Settings: nickname, TTL, node info, export fingerprint.
  - Map (Phase 6c): street map (areas saved for offline use) or radar; tap a person for Find.
  - Find: compass arrow + distance to a person's last shared position.
  - SOS: hold 3 s to send; note; "I'm safe" to cancel.
- **Storage:** SQLite via `sqflite_sqlcipher`, the whole file encrypted with a random key kept in
  secure storage (DECISIONS #65). Tables: messages, contacts, rooms (the room key itself goes
  in secure storage), outbox.
- **Message status:** queued → sent (TX_DONE) → delivered (DM_ACK, DMs only) → failed.
- **Android permissions:** `BLUETOOTH_SCAN` and `BLUETOOTH_CONNECT` on Android 12+, and location
  on Android ≤ 11. These are requested with clear rationale screens. Phase 6c also asks for
  location (when the Map tab or the share sheet first opens) and uses the internet for map tiles.
- **Background (Phase 7):** a foreground service keeps the BLE link alive while the app is
  minimised (`BoardLinkService.kt`, DECISIONS #117).

## 9. Libraries and tools

| Area | Choice | Why |
|---|---|---|
| App BLE | `flutter_reactive_ble` (was `flutter_blue_plus`) | Swapped in Phase 4 (DECISIONS #62): `flutter_blue_plus` now needs a paid licence for any for-profit use and pings its author's server at build time. `flutter_reactive_ble` is MIT, maintained, and supports Swift Package Manager. |
| App crypto | `cryptography` + `cryptography_flutter` | Required by owner. `cryptography_flutter` adds native speed-ups. |
| Key storage | `flutter_secure_storage` | Required by owner. Uses Android Keystore. |
| DB | `sqflite_sqlcipher` (was `sqflite`) | Same API as `sqflite`, plus SQLCipher encryption of the whole file (owner-approved 2026-12-06, DECISIONS #65). Maintained. |
| State | `provider` | Smallest learning curve for a beginner. |
| Permissions | `permission_handler` | Standard. |
| QR | `qr_flutter` (show), `mobile_scanner` (scan) | Standard, maintained. |
| Map (Phase 6c) | `flutter_map` + `latlong2`, OpenFreeMap vector tiles drawn by `flutter_map_vector_tiles` (DECISIONS #96) | BSD/Apache, maintained, works on web. Offline areas saved with `http` + `path_provider` (DECISIONS #96). |
| GPS (Phase 6c) | `geolocator` | Standard, MIT, supports Swift Package Manager. |
| Compass (Phase 6c) | Own platform channel `lorachat/heading` | `flutter_compass` is unmaintained and needs CocoaPods (DECISIONS #58). |
| Background | own Android service (was `flutter_foreground_task`) | Keeps the board connected with the screen off (DECISIONS #117). |
| Firmware BLE | `NimBLE-Arduino` **1.4.x** | Much lighter than the stock BLE stack. Version 1.4.x supports core 2.0.x. |
| E220 driver | Own thin driver (~150 lines) | The config is fixed, and a tiny driver keeps the radio interface injectable for mesh_core. |
| C++ tests | `doctest` (single header) + CMake | Simple and fast. |
| JSON in C++ tests | `nlohmann/json` (fetched by CMake) | Reads `vectors.json`. Tests only, not on the board. |
| Firmware build | `arduino-cli` + core `esp32:esp32@2.0.17` | Matches the hardware facts. |
| Merged .bin | `esptool.py merge_bin` | Core 2.0.x doesn't output a merged image. Offsets for the C3: bootloader 0x0, partitions 0x8000, boot_app0 0xE000, app 0x10000. |
| CI | GitHub Actions: `subosito/flutter-action`, `arduino/setup-arduino-cli` | Standard. |

## 10. Phases

Each phase ends with:
- CI green,
- a commit,
- a hand-off covering (a) what was built, (b) test steps, (c) what "pass" looks like.

The next phase starts only after the owner reports results.

**Phase 0 — Hardware bring-up (owner).**
A standalone sketch at `firmware/phase0_test/` that:
- sets E220 config mode, writes the config, and reads it back (`C1 00 06`);
- prints the node ID;
- sends a numbered ping every 5 s, and prints any received bytes with RSSI.

A checklist goes in `docs/PHASE0.md`. This phase does not block Phase 1.

**Phase 1 — Repo + CI.**
- Repo layout (§11), `CLAUDE.md`, `docs/DECISIONS.md`.
- `.devcontainer` with Flutter, arduino-cli, CMake, and g++.
- Workflows:
  - `firmware.yml`: produces a merged `.bin` artifact.
  - `app.yml`: produces an APK artifact, signed with a stable keystore from a GitHub secret so
    updates install over the old app.
  - `test.yml`: C++ and Dart tests.
- Firmware is a placeholder that prints the node ID and firmware version on USB serial.
  The app is a placeholder screen.

**Phase 2 — Protocol spec + codecs.**
- `protocol/PROTOCOL.md` and `vectors.json` come first.
- Then the C++ codec in mesh_core and the Dart codec in the app.
- Both must pass the vectors in CI. There are no hardware tests in this phase.

**Phase 3 — Radio driver + mesh_core + simulator.**
- The E220 driver and the mesh logic (§5) with injected radio and clock.
- Unit tests.
- `tools/sim`: 20 nodes, a configurable range graph, collisions when airtime overlaps. It
  reports delivery rate, latency, and airtime used.
- A serial console on the node (`send <text>`, `ping`, `stats`).
- Hardware test: 3 boards in a line, where the end boards can't hear each other directly.
  Messages must arrive via the middle board.

**Phase 4 — BLE bridge + minimal app.**
- NimBLE GATT service (§6).
- App: permissions, scan, connect, node info, and a raw debug screen that sends and receives
  `PING` frames and shows RSSI.
- Hardware test: 2 phones + 2 nodes exchange pings.

**Phase 5 — Identity + rooms.**
- Key generation and secure storage, nickname, ANNOUNCE, peer list.
- `#mesh` (as a chat until DECISIONS #123) and password rooms, chat UI, SQLite history, the 140-byte limit.

**Phase 6 — Direct messages.**
- DM encrypt/decrypt, ack and retry, delivery status, contacts.
- QR fingerprint verification, and the key-change warning.

**Phase 6b — Replies, reactions, notifications (added 2026-11-16).**
- Reply to a message (swipe or long-press); the quote travels as a 4-byte reference.
- Six fixed reactions (long-press), one per person per message.
- Local notifications for incoming messages, with inline reply from the notification.

**Phase 6c — Map, location sharing, Find, SOS (added 2026-12-06).**
- Location travels as encrypted typed bodies, like replies (PROTOCOL.md §3.6.2). No firmware change.
- Share into any chat: a one-off pin, or live every 2 min for 1 h (extendable).
- Map tab: street map with "save this area" for offline use, or a radar view; tap a person
  to open Find (compass arrow + distance).
- SOS: hold 3 s; sent in #mesh with TTL 7, repeated every 60 s until "I'm safe". It always
  alerts: red banner on every tab, strong haptic, notification even in muted chats.
- Demo mode: demo people stand around your real GPS position; Ada shares live and walks
  towards you; a demo control makes Mia send an SOS.

**Phase 7 — Robustness.**
- BLE auto-reconnect, the foreground service (also keeps live location sharing and SOS
  repeats going with the screen off), store-and-forward on the node.
- BLE passkey bonding, config from the app.
- A battery-voltage readout, if the board has a divider fitted.

**Phase 8 — Field test + tuning.**
- Range and multi-hop field tests, and tuning of TTL, delays, and suppression using sim + field
  data. Bug fixes. Tag `v1.0`.

**Phase 9 — iOS (later).**
- iOS build in CI on a macOS runner. Installing on a device needs an Apple developer account;
  details are decided when we get there.

## 11. Repo layout

```
CLAUDE.md
docs/            PLAN.md, DECISIONS.md, PHASE0.md
protocol/        PROTOCOL.md, vectors.json
firmware/
  lorachat_fw/   lorachat_fw.ino, radio_e220.*, ble_link.*
    src/mesh_core/   pure C++ (codec, dedupe, router, interfaces)
  phase0_test/   phase0_test.ino
  tests/         CMakeLists.txt + doctest unit/vector tests for mesh_core
tools/sim/       CMake simulator linking mesh_core
app/             Flutter project (lib/, test/, android/)
.devcontainer/   devcontainer.json
.github/workflows/  firmware.yml, app.yml, test.yml
```

Note: mesh_core sits under `lorachat_fw/src/` because arduino-cli only compiles subfolders of
a sketch if they are inside `src/`.

## 12. Testing and CI

- `test.yml` runs on every push and PR:
  - CMake build + doctest for mesh_core, including the vectors;
  - `flutter analyze`;
  - `flutter test`, including the Dart vectors and crypto round-trip tests;
  - a short simulator smoke run that fails if delivery is below a threshold.
- `firmware.yml` and `app.yml` run on every push and upload artifacts that are kept for 30 days.
- Hardware and BLE behaviour is only confirmed by the owner's tests and is never claimed from CI.

## 13. Risks and open questions

1. **Frequency legality.** 915 MHz is ISM in the Americas and some other regions, but not in
   Europe (868 MHz) or in some other countries. The owner should confirm that 915.125 MHz at
   22 dBm is allowed where the boards will be used.
2. **Airtime.** At 2.4 kbps the mesh saturates quickly, maybe a few messages per second at most
   across all users. The simulator in Phase 3 will give real numbers.
3. **Node ID collisions.** With 2 bytes of MAC, two of your boards could share an ID
   (unlikely for small fleets). The firmware prints its ID; if two collide, we add an override
   setting.
4. **BLE library licence.** Check `flutter_blue_plus`'s current terms in Phase 4.
5. **Android background limits.** Phones from some makers kill background BLE aggressively.
   Phase 7 may need per-device battery-optimisation steps.
