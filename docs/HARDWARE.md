# Hardware facts

Do not change these without asking the owner.

Two boards exist (DECISIONS #71). One firmware source; the radio is chosen at build time.

- **MCU:** ESP32-C3, Arduino core esp32 **2.0.x** (CI pins 2.0.17).
  - FQBN: `esp32:esp32:esp32c3:CDCOnBoot=cdc` (required, or USB serial shows nothing).
  - **Avoid** GPIO2, GPIO8, GPIO9 (strapping; GPIO9 only as the v2 button), GPIO18/19 (USB).
  - Never turn WiFi on.
- **Board v2 (default build): "LoRa Node v2.0"**, ESP32-C3-MINI-1-H4X + **RAK3172** (SX1262,
  RUI3 AT firmware). Pins in `firmware/lorachat_fw/board_pins.h`:
  - GPIO4 = C3 TX → RAK RX, GPIO5 = C3 RX ← RAK TX, UART1 at **115200 8N1**
  - GPIO6 → RAK NRST (active LOW), GPIO7 = green status LED, GPIO9 = BOOT button
  - GPIO3 = battery sense (ADC, 100k/100k divider: VBAT = reading × 2)
  - LoRa P2P, 915.125 MHz, preset SF7/125 kHz/CR 4/5/preamble 8 by default, 22 dBm.
- **Board v1 (`-DLORACHAT_E220`): ESP32-C3 SuperMini + E220-900T22D** on HardwareSerial(1):
  `Serial1.begin(9600, SERIAL_8N1, 5, 4)`.
  - GPIO4 = C3 TX → E220 RXD, GPIO5 = C3 RX ← E220 TXD, GPIO3 = AUX (HIGH = ready),
    GPIO6 = M0, GPIO7 = M1
  - Config `C0 00 06 00 00 62 00 41 93`: CH 65 = 915.125 MHz, 2.4 kbps, RSSI byte on,
    transparent mode, listen-before-talk on (DECISIONS #53). Wait for AUX HIGH before sending.
- An E220 board and a RAK3172 board **can't talk to each other**.
- **Packets:** 200-byte max LoRa packet, no built-in ACK or framing. Keep packets small.
- **Node ID** = last 2 bytes of the C3 MAC.
