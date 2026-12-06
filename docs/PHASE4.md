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
   `lorachat-fw-merged` → `lorachat_fw.merged.bin`. Flash both boards at **0x0** with
   https://esptool.spacehuhn.com.
   On the serial monitor after RESET you should see `fw 0.4.0` and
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
| 1 | Pair phone 1 with board A | Status bar shows `Board XXXX` (not DEMO). Board tab: node ID matches the serial monitor, firmware `0.4.0`. Serial prints `[BLE]  phone connected`. |
| 2 | Board tab → **Radio test** → **Ping all boards in range** | "Sent over LoRa", then **Board B** appears with a signal in dBm and a round trip of about 1–2 s. The log shows `RX PING from …`. |
| 3 | Pair phone 2 with board B. Wait ~30 s | Each phone's **People** tab shows the other person (they announce on connect). |
| 4 | Phone 1: #mesh → send "hello" | Phone 2 gets it, with a signal strength under the bubble. Phone 1's bubble shows "sent over radio". |
| 5 | Phone 1: DM phone 2 | Phone 2 gets it; phone 1's bubble turns into the green check (delivered). |
| 6 | Reply, react, and an inline reply from a notification | All arrive on the other phone. |
| 7 | Walk board A out of Bluetooth range of phone 1 (or power it off), then come back | The status bar shows the board is lost, with a buzz. **Reconnect** on the Board tab brings it back. |
| 8 | Phone 1: **Disconnect** on the Board tab | Serial prints `[BLE]  phone disconnected`; another phone can now find and pair the board. |
| 9 | Phase 6c over the radio: share a live location in the DM, use **Find**, then send an **SOS** (hold 3 s) and cancel it | Phone 2 sees the live location move, can Find phone 1, gets the red SOS banner and buzz, then "safe". |
| 10 | On each board's serial monitor: `ble` and `stats` | `ble` shows `MTU 247` while connected (lower is OK but tell me), and `dropped: too big 0`. |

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

Tests 1–8 pass. Test 9 is the over-the-air check of Phase 6c. Bluetooth and radio behaviour is
only ever confirmed by these tests; CI can't check them.
