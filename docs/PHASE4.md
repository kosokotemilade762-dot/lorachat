# Phase 4 — Bluetooth bridge hardware test

**Goal:** a phone talks to its board over Bluetooth, and two boards carry PINGs (and chat)
between two phones over LoRa.

## What you need

- 2 × ESP32-C3 + E220 boards, antennas on. Never transmit without an antenna.
- 2 phones: the Android phone (APK) and the iPhone (unsigned IPA via iloader), or two Androids.
- A laptop with a serial monitor for the boards (optional but useful).

## Get the builds

All from the latest green runs on this branch (GitHub → Actions):

| What | Workflow | Artifact |
|---|---|---|
| Board firmware | **Firmware** | `lorachat-fw-merged` → `lorachat_fw.merged.bin` |
| Android app | **Android app** | `lorachat-apk` → `app-release.apk` |
| iPhone app | **iOS app (unsigned)** | `LoRaChat-ipa` → `LoRaChat.ipa` (install with iloader, see CLAUDE.md) |

## Setup

1. **Flash both boards** at offset **0x0** with https://esptool.spacehuhn.com. Open a serial
   monitor at 115200 and press RST. Pass looks like:
   - `=== LoRaChat node XXXX, fw 0.4.0 ===`
   - `E220 config read-back: ... (OK)`
   - `Bluetooth: advertising as LoRaChat-XXXX`

   Write down both node IDs: board **A** and board **B**. Put them 1–3 m apart.
2. **Install the app** on both phones (version 0.5.1 in Settings → About).
3. Demo mode no longer exists on phones (DECISIONS #57): the app always uses the real board,
   and the first launch of 0.5.1 deletes leftover demo people and messages.

## Tests

| # | Do this | Pass looks like |
|---|---|---|
| 1 | Phone A: Board tab → **Pair board**. Allow Bluetooth ("Nearby devices" on Android, the Bluetooth prompt on iPhone). | Within a few seconds the list shows `LoRaChat-<A>` (and `LoRaChat-<B>`). |
| 2 | Tap `LoRaChat-<A>`. | Board tab shows **Connected**, Node ID = A, Firmware **0.4.0**, Hops 3. Board A's serial prints `[BLE]  phone connected`. The status bar shows the board. |
| 3 | Phone B: pair with board **B** the same way. | Same as 2, with B. |
| 4 | Phone A: Board tab → **Radio test** → **Send ping**. | Phone A: "Ping sent", then "Your board transmitted it", then **"Answer from board B · −xx dBm · round trip … ms"**. Phone B (Radio test open): **"Ping from board A · −xx dBm · your board answered it"**. |
| 5 | Phone B: **Send ping**. | Mirror of test 4. |
| 6 | Chats → **#mesh** on phone A: send "hello from A". | It turns "Sent over radio" on A and appears on phone B. Reply from B shows on A. |
| 7 | People tab: within ~10 s of the second phone connecting, **each** phone lists the other person (if not, tap **Announce now** on the Board tab). Scan each other's QR code (People → scan) in **both** directions. Start a DM A → B. | Both phones say "<name> is verified"; B receives the DM; A shows the green delivered check (ACK came back). |
| 8 | Switch board A off. | Phone A: Board tab shows **Lost the signal** within ~10 s. Switch it on, tap **Reconnect**: connected again. |
| 9 | Board tab → **Disconnect**. Turn Bluetooth off on the phone, then tap **Pair board**. | Board tab says **"Bluetooth is off. Turn it on, then try again."** with a **Try again** button. |

Tests 1–5 are the Phase 4 pass criteria (PLAN §10). Tests 6–7 run the Phase 5/6 chat code over
the real radio for the first time: report what you see, pass or not.

## If something fails

| Symptom | Check |
|---|---|
| "No board found" | Board running fw 0.4.0 (serial banner)? Phone within a few metres? On Android 11 or older, Location on. |
| Found but "Couldn't connect" | Another phone may already be connected to that board (one phone per board). Disconnect it, then retry. |
| Connected but Node ID stays `…` | Send me the board's serial output; the phone isn't getting notifications. |
| Ping "transmitted" but no answer | Both boards on fw 0.4.0 and config read-back OK? Serial `log on` on board B shows whether it heard the ping. |
| "Your board refused it" | The message says why (queue full / radio error). |

Send back: which tests passed, the round-trip times and RSSI from tests 4–5, and any serial
output around a failure.
