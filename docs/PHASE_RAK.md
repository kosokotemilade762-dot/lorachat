# Hardware test: RAK3172 boards + the competitor fixes (branch `competitor-fixes`)

**You need:**
- 2 × "LoRa Node v2.0" (ESP32-C3 + RAK3172) with antennas;
- 2 Android phones (A and B); test 10 also needs your 2 E220 boards;
- a laptop with Chrome for flashing and the serial monitor (115200 baud);
- optional: a LiPo cell for the battery check.

**Get the builds:** Actions tab → latest green runs on `competitor-fixes`:
- `lorachat-fw-rak3172` (firmware for the new boards);
- `lorachat-fw-e220` (for test 10);
- `lorachat-apk`.

Flash at 0x0 (README → "Flash a board"). Install the APK on both phones over the old one.

The app keeps your chats, but the database moves to schema v7 on first start. If anything looks
wrong after upgrading, note it before reinstalling.

Write down **pass / fail + what you saw** for each test. Serial logs help a lot when something
fails.

---

## 0. The RAK3172 comes up (fix 0)

1. Flash board 1, open the serial monitor and press reset.
2. Expect:
   - `=== LoRaChat node XXXX, fw 0.6.0 ===`;
   - on the first boot only, `[RAK] switching to LoRa P2P (AT+NWM=0, the module restarts)`;
   - an `info` line with `radio RAK3172 OK`, `air rate 5.5 kbps (code 2, 200 B frame ~318 ms on air)` and `22 dBm`.
3. Type `stats`. The last line reads `transmitted 0 frames ... | battery ... | cpu 80 MHz`.
4. Repeat with board 2. On board 1 type `ping`; board 2 should answer (`PONG`).

**Pass:**
- both boards say `OK`;
- ping gets a pong both ways;
- `cpu 80 MHz` is shown.

**If it says `CONFIG FAILED`**, copy the whole boot log. The two things the RAK manual left open
are whether the module echoes commands and the exact `AT+NWM=?` answer. The driver handles both
ways, but the log shows which one your module does.

## 1. Setup in 3 taps (fix 1)

Clear app data (Android Settings → Apps → LoRaChat → Storage → Clear) on phone A, then open the
app.

1. The name is already filled in (e.g. "Swift Heron 27"). Tap **Find my board**.
2. Allow Bluetooth (Android's dialog doesn't count as a tap).
3. Tap your board in the list.

**Pass:** you land in **#mesh** and can type and send right away. Taps 1 and 3 plus Send add up
to 3 taps.

## 2. Two boards alone: everything arrives (fixes 4, 5)

Phone A on board 1, phone B on board 2, a few metres apart.

1. Send 10 messages in #mesh from A, then 10 from B.
2. Open a DM between A and B and send 10 each way.
3. Watch the ticks on your own messages. They go: faded arrow (waiting for the board) → one tick (with
   the board) → on air → double tick (delivered, DMs only).
4. In #mesh, your messages show **"· heard by 1"** shortly after sending.
5. Long-press a received message (or look under it). It shows when it was sent and when it was
   received.

**Pass:**
- 40/40 messages arrive, in order;
- DMs reach the double tick;
- #mesh shows "heard by 1";
- the board's `stats` shows `relayed 0` (two boards never relay for each other).

## 3. Bluetooth drops, board inbox, "delayed" label (fixes 3, 4)

1. On phone B turn **Bluetooth off**. Its status bar says the board is lost.
2. Wait 1 minute, then send 3 #mesh messages and 1 DM from A.
3. Wait **3 more minutes**, then turn Bluetooth back on on B. Don't touch the app.
4. B should reconnect by itself within a few seconds ("Reconnecting…" → connected).
5. The 4 messages appear in order. Each one says **"delayed · sent HH:MM"** in amber, with the
   time A sent it.
6. Also try these. Each time the app should reconnect by itself, without tapping Pair:
   - (a) power-cycle board 2;
   - (b) walk away until it drops, then come back;
   - (c) put the app in the background for 5 minutes and open it again.

**Pass:**
- no messages are lost;
- the "delayed" label shows;
- every reconnect happens without you tapping anything.

If the board is off for long, the app gives up after 4 tries and shows **"Board not found"** with
a **Try now** button. That is expected.

## 4. Private room by QR, crosstalk (fixes 1, 7)

1. On A: Chats → new room "test" with any password. In the room, tap the **QR button**.
2. Before B joins, send 3 messages in "test" from A. B must show **nothing** (not even
   "unreadable message").
3. On B: tap **Scan invite** (in the join sheet) and scan A's screen. B joins "test".
4. Send messages both ways in "test".

**Pass:**
- B saw nothing before joining;
- after joining, messages flow both ways;
- board 2's `stats` still counted A's earlier frames as heard: they were relayed, not shown.

## 5. Urgent message (fix 10)

1. Lock phone B (screen off).
2. On A, in the DM with B, type "test urgent" and **long-press the Send button**. A toast says
   "Sent as urgent", and the bubble has an amber border with an "Urgent" tag.
3. B buzzes with a long vibration and sound. The text shows on the **lock screen**.
4. Don't open it. It should buzz again **every 30 s**.
5. Unlock B and open the DM. The repeats stop.
6. Send another urgent from A within 10 minutes. B gets a normal notification only (rate limit).
7. In #mesh, long-pressing Send says urgent is for DMs and private rooms.

**Pass:**
- the alert repeats every ~30 s until opened;
- it stops once the chat is opened;
- the second urgent is a normal notification.

Note: on Android, the "Urgent messages" notification channel can be muted in system settings.
Check it's on if nothing rings.

## 6. TX power, stats, battery (fix 8)

1. On A: Board tab → **Advanced** → **Transmit power** → tap **14 dBm**.
   - Board 1's serial shows `[RAK] TX power now 14 dBm (saved)`.
   - The chip stays on 14 after you leave and return to the screen.
2. Reset board 1 and type `info`. It should still say `14 dBm` (saved). Set it back to 22.
3. The same card shows "Since it was switched on: N packets, X on air", and N grows as you send.
4. Battery (optional): power board 1 from a LiPo instead of USB.
   - The Board tab shows a battery %, and `stats` shows `battery NNNN mV`.
   - Compare with a multimeter on the cell; it should be within ~100 mV.
   - On USB only, it says "unknown" or shows no %. That is expected.

**Pass:**
- power changes and survives a reset;
- the packet count goes up;
- the battery reading is within ~100 mV of the multimeter.

## 7. Airplane mode (fix 9)

1. Put both phones in **airplane mode** and turn Bluetooth back on.
2. Repeat a few messages from test 2 and the urgent test.
3. Open the Map tab in an area you never saved. The map is blank, with the hint to download.

**Pass:**
- chat works the same as before;
- the map shows only areas you saved.

## 8. Crowd behaviour (fix 2): simulator only

This needs many boards, so it's covered by the simulator in CI (20, 50 and 60 nodes). With 2
boards, only check that `ttl 7` on the console is accepted but sent frames are capped at 4 hops.
With `log on`, sent frames show `ttl 4`.

## 8b. Live location until stopped

1. On A, in the DM with B: pin button → **Share live until I stop**.
2. A's top bar shows a small live-location icon. On B, the bubble says
   "Sharing live · until they stop".
3. Leave it running for 15+ minutes with A's app open. B's position keeps updating.
4. Tap Stop on A (Map tab bar or the pin sheet). B shows "Live location ended".
5. Start it again, then close the app on A. After ~10 minutes, B shows the share as ended.

**Pass:**
- the share keeps going past 1 hour if you leave it;
- Stop ends it;
- a closed app is shown as ended after ~10 minutes.

## 9. Existing features still work

From `docs/PHASE4.md`, quickly repeat these with the RAK boards:
- test 9: map, location share, Find;
- the SOS button.

**Pass:** they behave as before.

## 10. E220 boards: thumbnails still work (regression)

Flash `lorachat-fw-e220` (fw 0.6.0) on both E220 boards. Run `docs/PHASE_IMAGES.md` tests 1–3.

**Pass:**
- thumbnails arrive as before;
- on the Board tab, Advanced → Transmit power says **"This radio always sends at 22 dBm"**.

---

**Report back:** pass/fail per test, plus serial logs for any failure. Radio and Bluetooth
behaviour is only proven by this test: the automated tests cover the logic, not the air.
