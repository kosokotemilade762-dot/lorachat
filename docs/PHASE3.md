# Phase 3 — Mesh relay hardware test

**Goal:** show that messages hop through a middle board. Three boards in a line; the two end
boards can't hear each other, so anything between them must be relayed by the middle one.

**Do Phase 0 first** on every board (`docs/PHASE0.md`): it proves the wiring and E220 config.

**Firmware:** artifact `lorachat-fw-e220-merged` → `lorachat_fw_e220.merged.bin` (E220 boards; `lorachat-fw-rak3172-merged` for PCB v2) from the latest green
**Firmware** run. Flash it at offset **0x0** with https://esptool.spacehuhn.com, on all three
boards. There's no app connection yet (Bluetooth arrives in Phase 4); you drive each board from
a serial monitor at **115200** baud (e.g. https://serial.huhn.me, line ending "Newline").

## What you need

- 3 × ESP32-C3 + E220, each with an antenna attached. Never transmit without an antenna.
- 1–3 laptops/phones with a serial monitor (one laptop is enough if you move the USB cable;
  the boards can run from USB power banks).

## Setup

1. Flash all three boards. On each, open the serial monitor and press RESET. You should see
   `=== LoRaChat node XXXX, fw 0.3.0 ===` and `E220 config read-back: ... (OK)`.
   Write down each node ID. Call them **A**, **B** (middle) and **C**.
2. Put them in a line: A — B — C. A and C must be **out of range of each other**, but each must
   be in range of B. Indoors, a few rooms or floors apart usually works; outdoors, a few
   hundred metres. Use step 3 to find the right spacing.
3. **Range check.** On A, type `ttl 0` (no relaying of A's own pings), then `ping`.
   - You want a `[PONG] from B`, but **no** `[PONG] from C`.
   - Do the same on C: a PONG from B only.
   - If A gets a PONG from C, move A and C further apart and repeat. Then type `ttl 3` on A
     and C to go back to the default.

## Tests

| # | Do this | Pass looks like |
|---|---|---|
| 1 | On **A**: `send hello from A` | C prints `[MSG] A: hello from A (… dBm, ttl 2)`. **ttl 2** (not 3) shows it came through one relay. B prints it too, with ttl 3. |
| 2 | On **C**: `send hello from C` | A prints it, with ttl 2. |
| 3 | On **A**: `ping` | `[PONG]` from **B and C**. C's round trip is longer (two hops each way). |
| 4 | On **A**: `ping <C's id>` (e.g. `ping 0C0D`) | Only C answers. |
| 5 | On **B**: `stats` | `relayed` has gone up (B forwarded A's and C's frames). |
| 6 | On **A**: send 10 messages quickly (`send 1`, `send 2`, …) | All 10 arrive at C, maybe a few seconds late. A sends at most 3 at once, then 1 every 2 s (the airtime limit); none is lost. |
| 7 | Power off **B**. On A: `send are you there` | C does **not** get it. Power B back on: messages flow again. |

Send me: each board's `info` and `stats`, any test that failed, and what the serial output
showed. The signal strengths (`dBm`) help me tune the relay timing in Phase 8.

## Optional: listen-before-talk (DECISIONS #53)

The simulator says the E220's built-in listen-before-talk would cut collisions a lot. It's off
in our fixed config. Don't change it yourself: tell me if you'd like to try it, and I'll make a
build that switches it on (one config byte) so you can compare test 6 with it on and off.

## What "pass" means for Phase 3

Tests 1–5 and 7 pass, and test 6 delivers all 10. Radio behaviour is only ever confirmed by
these hardware tests; CI can't check it.
