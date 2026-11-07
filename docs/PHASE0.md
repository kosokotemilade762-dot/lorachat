# Phase 0 — Hardware bring-up checklist

**Goal:** prove that each board's wiring, E220 config, and radio link work, before any real
firmware runs.

**Sketch:** `firmware/phase0_test/phase0_test.ino`. CI builds it as the artifact
`phase0-test-merged` (file `phase0_test.merged.bin`).

## Steps

1. Download `phase0-test-merged` from the latest green **Firmware** workflow run (Actions tab)
   and unzip it.
2. Flash **board A**:
   - open https://esptool.spacehuhn.com and click Connect;
   - choose the C3's port, pick `phase0_test.merged.bin` at offset **0x0**, and click Program.
3. Open a serial monitor at **115200** (for example the Arduino IDE monitor, or
   https://serial.huhn.me). Press RESET on the board.
4. Repeat for **board B**.
5. Put the boards about 1–2 m apart, with antennas attached. Never transmit without an
   antenna; it can damage the E220.

## Checklist (per board)

- [ ] Serial shows `=== LoRaChat Phase 0 test ===`.
      If you see nothing, check that the firmware was built with `CDCOnBoot=cdc` (CI does this)
      and press RESET.
- [ ] `MAC:` and `Node ID:` are printed. Write down each board's Node ID; it's the last
      2 MAC bytes.
- [ ] `AUX at boot: HIGH`.
      If LOW, check that GPIO3 goes to AUX and that the E220 has 3.3–5 V power and GND.
- [ ] `Write response: C1 00 06 00 00 62 00 41 83 (OK)`.
- [ ] `Read-back: C1 00 06 00 00 62 00 41 83 (MATCHES CONFIG)` and `CONFIG OK`.
      - If you get no bytes: TX/RX may be swapped (GPIO4 → E220 RXD, GPIO5 ← E220 TXD), or
        M0/M1 aren't wired (GPIO6/GPIO7).
      - If you get wrong bytes: the module may have been set to another UART baud earlier.
        Tell me what you see.
- [ ] No `WARN: AUX stuck LOW` lines.
- [ ] `[TX] PING XXXX #n` appears about every 5–6 s.
- [ ] `[RX] ... RSSI -NN dBm` shows the **other** board's ping text, for example
      `txt: PING 1A2B #3`.

## Pass

Both boards show `CONFIG OK`, and each one prints the other's pings with a sensible RSSI.
At 1–2 m that is roughly −20 to −60 dBm.

Optional range check: walk board B away until pings stop. Note the distance and the last RSSI;
this is useful for tuning later.

## Report back

Send me, for each board:
- the Node ID,
- the read-back line,
- one `[RX]` block.

Also tell me any failed checklist items, with the exact serial output.
