# Thumbnails in DMs + air rate — hardware test

**Goal:** two Android phones on two E220 boards send each other a thumbnail in a DM at a
chosen air rate, and text keeps working while it loads. DECISIONS #67–#70.

How it works, in short:
- The sender's phone shrinks the photo to a tiny WebP (≤ 900 bytes, about 64 × 48) and
  encrypts it.
- Only the **offer** goes out at first. It is one packet with the first piece of the image, and
  the other phone ACKs it like a DM.
- The other phone shows **Tap to load**. Tapping asks for the rest: 2–6 more packets.
- Lost packets are asked for again for up to 2 minutes, then the bubble says **Incomplete**.
- Boards send image packets last, with a text slot between them, and skip them while the
  channel is busy.

## What you need

- 2 × ESP32-C3 + E220 boards with antennas. Never transmit without one.
- 2 Android phones. (An iPhone can send and receive thumbnails from the `ios-thumbnails-tutorial` branch on: see `docs/PHASE_IOS.md`.)
- The laptop serial monitor (https://serial.huhn.me, 115200 baud, "Newline").

## Setup

1. **Firmware:** Actions → latest green **Firmware** run on the `photo-thumbnails` branch →
   `lorachat-fw-merged` (on later branches the E220 image is called **`lorachat-fw-e220`**;
   never flash `lorachat-fw-rak3172` onto an E220 board). Flash both boards at **0x0** (https://esptool.spacehuhn.com).
   After RESET the serial monitor shows `fw 0.5.0`. Type `info`: it should say
   `air rate 2.4 kbps` (your boards keep the rate they had, 2.4 by default).
2. **App:** the APK (`lorachat-apk`) from the same branch's **Android app** run. Install it over
   the old one: your chats are kept. Settings → About shows **0.5.0**.
3. Pair each phone with its own board, as in PHASE4.md. Wait until each phone shows the other
   person on the **People** tab.
4. Optional but useful first: the bench test in `docs/BENCH_IMAGES.md` (real airtime per rate).

## Tests

| # | Do this | Pass looks like |
|---|---|---|
| 1 | Each phone: **Board** tab, scroll to **Air rate** | **2.4 kbps** is selected, and it says "One full packet takes 696 ms on air". If instead it says "Update the board's firmware…", the board isn't on 0.5.0. |
| 2 | Phone 1: tap **9.6 kbps** → **Switch**. Then the same on phone 2 | The chip moves to 9.6 and it says **196 ms**. Each board's serial monitor prints `[E220] air rate now 9.6 kbps (saved)`. Board `info` agrees. |
| 3 | Phone 1 → DM phone 2 with a short text | Delivered (green check), as before. Proves both boards are on the same rate. |
| 4 | Phone 1, in the DM: picture button (left of the text field) → pick any photo | A sheet shows the thumbnail and a line like **Thumbnail · 820 B · 6 packets · ~5 s at 9.6 kbps**. |
| 5 | Tap **Send thumbnail** | Phone 1: the picture in a bubble, then the green check (the offer was ACKed). Phone 2: a bubble with **Tap to load** and a notification "🖼 Thumbnail". Nothing more goes on the air until phone 2 taps. |
| 6 | Phone 2: tap **Tap to load** | A ring fills (Loading 2/6, 3/6 …) and the picture appears, usually within **5–20 s**. It's the same picture, just tiny and soft. |
| 7 | Phone 2 sends a thumbnail to phone 1 | Same as 4–6, the other way. |
| 8 | **Text while a thumbnail loads:** phone 1 sends a thumbnail; phone 2 taps load; at once, phone 1 sends 3 short DMs and a #mesh message | The text arrives within a few seconds as usual, in the middle of the loading. The thumbnail still finishes, maybe a little later. |
| 9 | **Restart:** phone 1 sends a thumbnail. Before tapping, close the app on phone 2 completely and open it again. Tap load within 10 minutes | It still loads (the offer is saved; the sender keeps the image for 10 min). |
| 10 | **Loss:** take the boards to the spot from the bench test where 70–95 of 100 packets arrive (or far apart, different rooms). Send a thumbnail and load it | It completes, maybe slower (the ring pauses, then continues: that's a re-request). If it shows **Incomplete (x/6)**, tap it once to try again. Tell me how often it needed that. |
| 11 | **2.4 kbps:** set **both** boards back to 2.4 (Board tab), then repeat 4–6 | The sheet warns that 2.4 kbps is slow. The thumbnail loads in roughly **15–40 s**. |
| 12 | **Mismatched rates:** set only board A to 9.6, leave B at 2.4. Send a DM | The DM is **not** delivered (red after the retries): boards on different rates can't hear each other. Set both back to the same rate afterwards. |
| 13 | On both serial monitors: `stats` | The line ends with `images: over budget 0, no room 0, channel busy N (busy now X%)`. Note the numbers. |
| 14 | (Optional) iPhone with the IPA from this branch | Receives and loads a thumbnail. (Older builds: the picture button said sending works on Android only; see `docs/PHASE_IOS.md`.) |

**Pass overall:** tests 5–8 work at 9.6 kbps, and test 11 works at 2.4 kbps. Test 10 completes,
with at most one tap on "Incomplete".

Send me:
- which tests failed, and the phone models;
- for tests 6, 10 and 11, roughly how long loading took;
- both boards' `stats` lines (test 13);
- the bench table from `docs/BENCH_IMAGES.md`, if you ran it.

## Notes

- Air rate: every board in your group must use the same one, and the boards save it.
  - Faster rates reach less far: each step up costs some range.
  - 9.6 kbps is a good middle for thumbnails; for maximum range, stay at 2.4.
- Thumbnails stay small on purpose: 900 bytes is about 6 packets.
  - At 2.4 kbps that is ~4 s of airtime, plus pauses so text can go in between.
  - On a busy mesh, boards send image packets only when there's room.
- The app never loads a thumbnail by itself: nobody's airtime is used unless they tap.
