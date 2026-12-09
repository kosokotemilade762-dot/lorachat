# Phase 4 — Bluetooth link to a real board

**Goal:** the app talks to a real ESP32-C3 + E220 board over Bluetooth, and two phones chat
through two boards over LoRa. Everything from Phases 5–6c (rooms, DMs, replies, reactions,
locations, SOS) now goes over the real radio.

## What you need

- 2 × ESP32-C3 + E220 boards, each with an antenna attached. Never transmit without one.
- 2 phones (Android is the main target; your iPhone works for testing).
- A laptop for flashing and the serial monitor (https://serial.huhn.me, 115200 baud, "Newline").

## Setup

1. **Firmware.** Actions → latest green **Firmware** run (on the `phase-4` branch) →
   `lorachat-fw-e220-merged` → `lorachat_fw_e220.merged.bin` (E220 boards; `lorachat-fw-rak3172-merged` for PCB v2). Flash both boards at **0x0** with
   https://esptool.spacehuhn.com.
   On the serial monitor after RESET you should see `fw 0.4.2` and
   `Bluetooth: advertising as LoRaChat-XXXX`. Note each board's ID.
2. **App.** Install the APK (`lorachat-apk`) or the IPA (`LoRaChat-ipa`, with iloader) from the
   same branch's runs. Your chats and keys are kept.
3. On each phone: **Board** tab → make sure **Use the demo board** is **off** → **Pair board**.
   - Android asks for "Nearby devices" (Android 12+) or Location (Android 11 and older): allow.
   - iPhone asks for Bluetooth: allow.
4. Each phone picks **its own** board from the list (match the ID from step 1).

## Tests

| # | Do this | Pass looks like |
|---|---|---|
| 1 | Pair phone 1 with board A | Status bar shows `Board XXXX` (not DEMO). Board tab: node ID matches the serial monitor, firmware `0.4.2`. Serial prints `[BLE]  phone connected`. |
| 2 | Board tab → **Radio test** → **Ping all boards in range** | "Sent over LoRa", then **Board B** appears with a signal in dBm and a round trip of about 1–2 s. The log shows `RX PING from …`. |
| 3 | Pair phone 2 with board B. Wait ~30 s (or tap **Announce now** on the Board tab) | Each phone's **People** tab shows the other person (they announce on connect, again 20 s later, and answer anyone new: DECISIONS #68). Scan each other's QR code in **both** directions: both phones say "<name> is verified". Scanning someone not heard yet says "Code saved" and they turn verified once heard. |
| 4 | Phone 1: #mesh → send "hello" | Phone 2 gets it, with a signal strength under the bubble. Phone 1's bubble shows "sent over radio". |
| 5 | Phone 1: DM phone 2 | Phone 2 gets it; phone 1's bubble turns into the green check (delivered). |
| 6 | Reply, react, and an inline reply from a notification | All arrive on the other phone. |
| 7 | Walk board A out of Bluetooth range of phone 1 (or power it off), then come back | The status bar shows the board is lost, with a buzz. **Reconnect** on the Board tab brings it back. |
| 8 | Phone 1: **Disconnect** on the Board tab | Serial prints `[BLE]  phone disconnected`; another phone can now find and pair the board. |
| 8b | Board names (DECISIONS #69): phone 1, Board tab → **Name it** → keep "<your name>'s board" → **Save**. Then **Disconnect**, and on phone 2 tap **Pair board** | Phone 1's status bar shows the name; serial prints `[NAME] "…" (owner …)`. Phone 2's scan list shows the new name, not `LoRaChat-XXXX`. If phone 2 pairs board A, it sees "named by its owner" and no **Rename** button. Power-cycle board A: the name is still there (`name` on the serial monitor). `name reset` puts it back to `LoRaChat-XXXX`. |
| 9 | Phase 6c over the radio: share a live location in the DM, use **Find**, then send an **SOS** (hold 3 s) and cancel it | Phone 2 sees the live location move, can Find phone 1, gets the red SOS banner and buzz, then "safe". |
| 9b | SOS alarm (DECISIONS #67): send an SOS from phone 1 three times: (a) phone 2's app open, (b) phone 2's app in the background, (c) phone 2 locked. Each time tap **I see it** | (a) A full-screen red alert covers phone 2 and buzzes every few seconds until **I see it**; the red banner stays. (b)/(c) Android: the alert rings, vibrates and (when locked) lights the screen full-screen until **I see it**. iPhone: a banner with sound every ~6 s until **I see it** or you open the app. After **I see it**, phone 1's repeats (every 60 s) stay quiet. |
| 10 | On each board's serial monitor: `ble` and `stats` | `ble` shows `MTU 247` while connected (lower is OK but tell me), and `dropped: too big 0`. |
| 11 | Serial monitor right after RESET (listen-before-talk, DECISIONS #53) | `E220 config read-back: C1 00 06 00 00 62 00 41 93 (OK)`. A `MISMATCH` means the new config didn't stick: tell me. |
| 12 | Update the app over your old install (encrypted database, DECISIONS #65) | Your chats, contacts and rooms are all still there after the update. |
| 13 | Phone 1: #crew or #mesh → pin icon → turn on **Approximate (about 1 km)** → **Send** | Phone 2's pin is up to ~1 km from phone 1's real spot; phone 1's bubble says "Approximate (about 1 km)". |
| 14 | Phone 1: share live in a **room**; on board A's serial monitor type `log on` | Each live update is transmitted twice, about 20 s apart (same msg_id). Phone 2 shows one bubble that moves. |
| 15 | Phone 2: tap phone 1 on the **Map**, then **Find** | Signal bars and dBm under the position. Far apart (one bar), it says "Weak signal". As minutes pass without an update, the circle on the map and "within ~X" on Find grow. |
| 16 | Settings → **Location history** → **1 hour**, then look at an old location bubble (over 1 h old) | It says "Position deleted from this phone"; the chat message is still there. |

Send me: which tests failed, both boards' `ble` and `stats` output, the phone models, and the
Radio test signal and round-trip numbers (with roughly how far apart the boards were).

## If something goes wrong

- **No boards in the list:** is the serial monitor showing `advertising`? Is Bluetooth on? On
  Android 11 and older, Location must be on too. The Board tab says what it thinks is wrong.
- **Pairing works but nothing arrives on the other phone:** run the Radio test. If the other
  board doesn't answer the ping, it's a radio problem (antennas, distance, Phase 0 config),
  not Bluetooth.
- **iPhone:** if the board never shows up, Settings → LoRaChat → Bluetooth must be on.

## What "pass" means for Phase 4

Tests 1–8 and 11–12 pass. Test 9 is the over-the-air check of Phase 6c; tests 13–16 check the
location privacy and weak-signal changes (DECISIONS #65–#66). Bluetooth and radio behaviour is
only ever confirmed by these tests; CI can't check them.
