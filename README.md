# LoRaChat

An off-grid messenger. A phone app talks over Bluetooth to a small LoRa board, and the
boards relay messages to each other in a mesh. When somebody has internet, messages use that
too, and one phone with signal helps the whole group.

- **Boards:** ESP32-C3 + RAK3172 ("LoRa Node v2.0", the default build) or ESP32-C3 + E220-900T22D
  (board v1). The two radios can't hear each other: use the same kind on every board.
- **App:** Flutter, Android first; iOS by sideloading.

## Networks and privacy

- No account, no server of ours, no analytics, no ads and no crash reporting. Your name, keys and
  messages stay on your phone (encrypted database). Boards relay encrypted frames and never see
  message text.
- Radio and Bluetooth work without any internet, in airplane mode too, as long as Bluetooth is on.
- **Internet is on by default** (Settings → "Use the internet"), after a notice at the first start.
  Direct and group messages also go to a few public [Nostr](https://nostr.com) relays. They are
  locked before they leave the phone. A relay can't read them or tell who they are for, but it sees
  your IP address and when you send. A group can be set to "Radio only". The public SOS, photos,
  live locations and disappearing chats never use the internet.
- **The map** saves tiles from OpenFreeMap when you tap download. Browsing it shows saved tiles only.
- CI checks (`tools/check_offline.sh`):
  - no tracking or cloud packages;
  - network code only in the map download and in one file for the relays;
  - no extra network permissions on Android;
  - no WiFi in the firmware.
- The QR scanner reads codes on the phone with a pure-Dart decoder and the standard camera
  plugin: no Google ML Kit, nothing sent anywhere (DECISIONS #82).

## How it works: system architecture

LoRaChat is two programs. The **phone app** does the thinking: chats, encryption, receipts and
retries. The **board** does the carrying: it sends locked packets by radio and passes on packets
for others.

```mermaid
flowchart LR
  PA["Phone A<br/>locks the message"] <-->|Bluetooth| BA["Board A"]
  BA <-->|LoRa radio| R["Relay board<br/>any other board"]
  R <-->|LoRa radio| BB["Board B"]
  BB <-->|Bluetooth| PB["Phone B<br/>opens the message"]
```

Every board runs the same program and relays for the others, so the mesh has no center. A relay is
only needed when two boards can't hear each other directly.

### What happens when you send a direct message

1. **Phone A** saves the message in its encrypted database and shows it at once.
2. **Phone A** locks it with a key made from A's private key and B's public key. Phone B can make
   the same key. Boards never have it.
3. **Bluetooth** moves the locked packet to board A. The phone chooses the destination and the hop
   limit. The board adds its own address as the sender, and an error check.
4. **Board A** waits for a quiet channel and sends the packet by LoRa.
5. **Other boards** drop copies they have already seen. For a new packet they lower the hop limit
   (it starts at 3, at most 4), wait a short time and send it on. A board that hears enough other
   copies first stays silent.
6. **Board B** gives the packet to phone B. If no phone is connected, it keeps up to 32 packets for
   up to 1 hour.
7. **Phone B** opens the message and sends a receipt back. Phone A then shows "delivered". With no
   receipt, phone A sends the message up to 4 times and then shows "failed". If it hears phone B
   within an hour, it starts one new round of tries for a failed text by itself.

Phone A needs phone B's public key first. It arrives in B's announce, a small public packet with a
name and a key.

**Rooms** work the same way, with one key made from the room name and password. Only phones one hop
away send a receipt for a room message. There is no public chat: the only thing that goes to everyone
is an **SOS**. It travels under a key every LoRaChat phone has (`#mesh` in the code).

### When somebody was away

- **Groups:** when two members come within Bluetooth range, each phone gives the other what it missed
  in the last 6 hours. With nobody close, "Get the last 5" asks over LoRa, only on a tap.
- **Direct messages:** boards that heard one nobody confirmed keep it, still locked, for up to 30
  minutes, and send it when they hear that person's board (firmware 0.8.0).
- **Photos** go in full from phone to phone, in direct messages only. Over LoRa there is a tiny preview.

### Inside the phone app (Flutter)

```mermaid
flowchart TD
  UI["Screens<br/>ui/"] --> CHAT
  UI --> FEAT["Feature services: location, SOS, profiles, alerts<br/>location/ profile/ notify/"]
  FEAT --> CHAT["Chat core: ChatStore + ChatService<br/>chat/"]
  CHAT --> CRYPTO["Encryption<br/>crypto/"]
  CHAT --> PROTO["Message formats<br/>protocol/"]
  CHAT --> MEDIA["Thumbnails<br/>media/"]
  CHAT --> STORE["Encrypted database + secure key storage<br/>storage/"]
  CRYPTO --> STORE
  CHAT --> LINK["Board link: real or demo<br/>link/ demo/"]
  LINK -->|Bluetooth| BOARD["Board"]
```

The folders are in `app/lib/`. `ChatStore` holds the chats, people and messages. `ChatService`
builds and reads packets, waits for receipts and retries. The rest of the app doesn't know whether
the board is real or the demo one.

### Inside the board (ESP32-C3, C++)

```mermaid
flowchart TD
  PHONE["Phone"] <-->|Bluetooth| BLE["Phone link<br/>ble_phone"]
  BLE <--> NODE["Mesh node: copies, relays, send order<br/>mesh_core/mesh_node"]
  NODE <--> INBOX["Phone inbox: kept while the phone is away<br/>mesh_core/phone_inbox"]
  NODE --> FMT["Packet formats<br/>mesh_core/frame, ble_msg"]
  NODE <--> RADIO["Radio driver<br/>radio_rak3172 or radio_e220"]
  RADIO <-->|LoRa| MESH["Other boards"]
```

The code is in `firmware/lorachat_fw/`, with `mesh_core` under `src/`. `mesh_core` is plain C++
with no hardware calls, so the same relay code also runs in the unit tests and the simulator.

### Rules that hold the design together

- **The board never sees message text.** Encryption happens only in the app. A board can read a
  packet's address, but not a direct message or a private room.
- **A packet is 200 bytes at most.** LoRa is slow and boards share one channel, so a text is limited
  to 140 bytes.
- **Both programs share one format.** It is written once in
  [protocol/PROTOCOL.md](protocol/PROTOCOL.md), and the Dart and C++ code must pass the same test
  vectors.

Where each folder is: [docs/REPO_MAP.md](docs/REPO_MAP.md). What is built and what still needs a
phone or board test: [docs/STATUS.md](docs/STATUS.md).

## Get the builds

Everything builds in GitHub Actions. Open the repo's **Actions** tab, pick the latest green
run of a workflow, and download its artifact from the **Artifacts** section at the bottom.

| What | Workflow | Artifact |
|---|---|---|
| Board v2 firmware (RAK3172) | Firmware | `lorachat-fw-rak3172` |
| Board v1 firmware (E220) | Firmware | `lorachat-fw-e220` |
| Android app | Android app | `lorachat-apk` → `app-release.apk` |
| iPhone app (unsigned) | iOS app (unsigned) | `LoRaChat-ipa` |

## Flash a board

1. Unzip the firmware artifact to get the merged `.bin`.
2. Open https://esptool.spacehuhn.com in Chrome or Edge and plug in the board over USB.
3. Click **Connect** and pick the board's port.
4. Write the `.bin` at offset **0x0**.
5. Unplug and replug the board. A serial monitor at 115200 baud shows `=== LoRaChat node ...`.
   Type `help` for console commands.

## Install the app

**Android (sideload):**
1. Unzip `lorachat-apk` and copy `app-release.apk` to the phone.
2. Open it and allow "install unknown apps" for your file manager when asked.

Updates install over the old app only if CI signs with the repo's release key. The release
key comes from the `ANDROID_KEYSTORE_BASE64` and `ANDROID_KEYSTORE_PASSWORD` secrets, made once
with `tools/make_android_keystore.sh`.

**iPhone (free Apple ID, 7-day sideload):**
1. Install `LoRaChat.ipa` with iloader.
2. Turn on Developer Mode and trust your Apple ID on the phone.

Full steps are in [docs/BUILD.md](docs/BUILD.md) under "iOS sideload testing".

## First run

1. Open the app. You get a random nickname; change it if you like.
2. Tap **Find my board**, allow Bluetooth, then tap your board.
3. Pick someone nearby to write to, make a group, or scan a friend's invite.

Private rooms are shared by QR code: in a room, tap the QR button and let a friend scan it.

## Build locally (optional)

```bash
# mesh_core unit tests and the 20/50-node simulator
cmake -S firmware/tests -B build/tests && cmake --build build/tests && ctest --test-dir build/tests
cmake -S tools/sim -B build/sim && cmake --build build/sim && ./build/sim/lorachat_sim --help

# firmware: RAK3172 (default), then E220
arduino-cli compile --fqbn esp32:esp32:esp32c3:CDCOnBoot=cdc firmware/lorachat_fw
arduino-cli compile --fqbn esp32:esp32:esp32c3:CDCOnBoot=cdc \
  --build-property "compiler.cpp.extra_flags=-DLORACHAT_E220" firmware/lorachat_fw

# app
cd app && flutter pub get && flutter analyze && flutter test
```

## Docs

- [docs/PLAN.md](docs/PLAN.md): the plan (source of truth)
- [protocol/PROTOCOL.md](protocol/PROTOCOL.md): the radio, BLE and crypto wire formats, with
  golden vectors in `protocol/vectors.json`. The C++ and Dart codecs both pass them in CI.
- [docs/DECISIONS.md](docs/DECISIONS.md): decisions made along the way
- [docs/PHASE4.md](docs/PHASE4.md), [docs/PHASE_IMAGES.md](docs/PHASE_IMAGES.md),
  [docs/PHASE_RAK.md](docs/PHASE_RAK.md): hardware test steps
