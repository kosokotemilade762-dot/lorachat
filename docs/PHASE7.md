# Phase 7 hardware test: robustness

Needs: 2 boards on **firmware 0.5.0**, 2 phones on **app 0.5.0**, the serial monitor for
board A. Run `docs/PHASE4.md` first or alongside (owner's choice, 2026-12-06).

Flash both boards (Firmware workflow → `lorachat_fw_e220.merged.bin` on E220 boards, `lorachat_fw_rak3172.merged.bin` on PCB v2, at 0x0). After RESET the serial
monitor shows `fw 0.5.0` and `Bluetooth: advertising as …, passkey lock off`.

| # | Do this | Pass looks like |
|---|---|---|
| 1 | **Auto-reconnect.** Pair phone 1 with board A. Unplug board A for 20 s, plug it back in | Status bar: "Signal lost", Board tab "Reconnecting by itself…". Within ~30 s of the board booting, phone 1 is connected again without you tapping anything. |
| 2 | Close LoRaChat completely on phone 1 and open it again | It connects to board A by itself. |
| 2b | **iPhone only:** connected, press the home button (LoRaChat in the background). Unplug the board for 1 min, plug it back in, wait 30 s, then have phone 2 send a DM | Without opening LoRaChat, the DM notification arrives. Opening the app shows it connected (Board tab "Waiting for <board>" appears only while it's unplugged). |
| 3 | Board tab → **Disconnect**, wait 1 min | It stays disconnected (no auto-reconnect). **Pair board** → board A brings auto-reconnect back. |
| 4 | **Background (Android).** Phone 1 connected; lock the screen for 5 min while phone 2 sends 3 messages to #mesh and a DM | A quiet "LoRaChat — Connected to <board>" notification sits in the shade. All 4 messages notify phone 1 while locked; phone 2's DM turns delivered. (iPhone: messages arrive while the app is in the background; iOS may delay some.) |
| 5 | **Store-and-forward.** Phone 1: turn Bluetooth off. Phone 2: send 3 messages to #mesh and 1 DM to phone 1. Wait until phone 2's DM shows failed. Turn phone 1's Bluetooth back on | Phone 1 reconnects and gets all 4 messages within a few seconds. Phone 2's failed DM turns into the green delivered check. |
| 6 | Board A serial: `passkey` before step 5's reconnect | `stored 4`. After the reconnect, `stored 0`. |
| 7 | **Hops.** Board tab → **Hops** → 5 | Board A's serial `info` shows `ttl 5`. |
| 8 | **Passkey lock.** Phone 1 (the owner, board named in PHASE4.md 8b): Board tab → **Passkey lock** → **Turn on** → `482913` → **Lock** | Snackbar tells you the code; serial prints `[LOCK] passkey set (482913); restarting`. The board restarts, phone 1 reconnects, and the phone asks to pair: type `482913`. Then everything works as before. |
| 9 | Phone 2: disconnect from board B, scan, and try board A | It can see board A, but pairing asks for a code; a wrong code fails (serial `passkey` shows `failed pairings 1`) and phone 2 can't send through board A. |
| 10 | Phone 2 (not the owner) connected to its own board B: Board tab | **Passkey lock** has no button ("Only the owner can turn it on" or "Name the board first"). |
| 11 | Board A serial: `passkey off` | It restarts open; phone 1 reconnects (Android may need the old pairing removed in Bluetooth settings: "Forget"). |
| 12 | Board A serial: `reset` | Name, owner, passkey and pairings are gone: scanning shows `LoRaChat-XXXX` again. |

Send me: which tests failed, phone models and OS versions, and board A's `passkey`, `ble`
and `stats` output after test 5.

Known limits:
- Swiping LoRaChat away from recent apps stops everything, on Android and iPhone.
- iPhone: in the background, incoming messages, SOS alerts and reconnecting work; your own
  live location and SOS repeats pause until you open the app (iOS stops app timers).
- Some Android phones (Xiaomi, Huawei, Samsung "deep sleep") kill background apps anyway:
  set LoRaChat's battery use to **Unrestricted**.
- After changing or clearing the passkey, Android may keep the old pairing: forget the board
  in Bluetooth settings if reconnecting fails.
