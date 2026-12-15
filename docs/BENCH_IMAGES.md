# Bench test: E220 air rates (for thumbnail images)

This test measures, for each E220 air rate:
- how long one 200-byte packet really takes (UART hand-off + time on air);
- how many packets arrive.

The firmware's airtime numbers are estimates until then (PROTOCOL.md §6.1).
Needs **2 boards** with the latest firmware and a USB cable to each, or one at a time. It
takes about 15 minutes.

You type the commands in a serial monitor at **115200 baud**, line ending "Newline":
- Arduino IDE → Tools → Serial Monitor; or
- https://serial.huhn.me in Chrome.

## 1. Same rate on both boards

On **each** board, type:

```
rate 2.4
info
```

`info` must show `air rate 2.4 kbps` and `radio OK`. The rate is saved in the board's flash,
so it survives a reset.

> Every board in the mesh must use the same rate. A board at a different rate hears nothing
> from the others. If a board seems deaf, type `info` and check its rate.

## 2. Measure

Put the boards about 2 m apart.

1. **Board B** (receiver): `bench rx`
2. **Board A** (sender): `bench tx 100 200`. It sends 100 packets of 200 bytes, each as soon as
   the radio is free. When it's done, it prints `[BENCH TX] ...` lines.
3. **Board B**: `bench report`

Write down these values in the table below:
- from A's `[BENCH TX]` line: `write to AUX HIGH avg` and `AUX LOW avg`;
- from B's report: `received X of 100`, `RSSI avg`, and `ms per frame`.

Then repeat steps 1–2 with `rate 4.8`, `rate 9.6` and `rate 19.2`. Always change **both**
boards, then go back to the rate you want to use.

| Rate | Write to AUX HIGH avg (ms) | AUX LOW avg (ms) | Received / 100 | RSSI avg | ms per frame (B) |
|---|---|---|---|---|---|
| 2.4 | | | | | |
| 4.8 | | | | | |
| 9.6 | | | | | |
| 19.2 | | | | | |

What the numbers mean:
- **Write to AUX HIGH**: from the moment the C3 starts sending the packet to the E220 until the
  E220 says "done". That's the UART time (about 210 ms for 200 bytes at 9600 baud) plus the
  airtime. The firmware's estimate is printed next to it.
- **Received / 100**: should be 98–100 at 2 m. If it's lower at higher rates, that rate is too
  fragile for your setup.
- **ms per frame**: how fast packets can follow each other at that rate. That sets how long a
  thumbnail takes.

Send me the table. I'll replace the estimates in `firmware/lorachat_fw/src/mesh_core/airtime.cpp`
with your measurements, so the app's "~X s" estimate is right.

## 3. With real loss (optional, recommended)

The app repairs lost image chunks itself (the E220 has no acknowledgements). To see it working,
the link needs to lose some packets:
- move the boards apart (other rooms, or outdoors) until `bench report` shows 70–95 received; or
- take the antenna off the receiving board. **Never transmit without an antenna on the
  sending board**: it can damage the E220.

Write down where you were and the received count at 9.6 kbps. You'll use the same spot for
the thumbnail loss test in `docs/PHASE_IMAGES.md`.

## Notes

- Bench packets are `DEBUG` frames with TTL 0, addressed to the sender itself. Other boards
  don't relay them and don't pass them to a phone, so a connected app isn't affected.
- `bench tx 100 200 300` adds a 300 ms gap between packets (to check whether back-to-back
  sending loses more).
- Higher rates are less sensitive (about 3 dB for each doubling). Don't expect 19.2 kbps to
  reach as far as 2.4 kbps.
