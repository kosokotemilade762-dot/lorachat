# CLAUDE.md — LoRaChat

Off-grid BitChat-style messenger:
- a Flutter app (Android first) talks over BLE to an ESP32-C3 + E220 LoRa node;
- the nodes relay to each other in a flood mesh.

**`docs/PLAN.md` is the source of truth.** If something in it looks wrong, tell the owner;
don't silently change it. Decisions not covered by the plan go in `docs/DECISIONS.md`.

## Current phase

**Phase 4 — BLE bridge + real app link: built 2026-12-06, waiting for the owner's hardware
test** (`docs/PHASE4.md`, 2 boards + 2 phones). Phase 6c (map, location, Find, SOS) was built
just before it and is tested at the same time, now over real radios (PHASE4.md test 9).
The owner reports the boards work (2026-12-06).
Also built on 2026-12-06 at the owner's request, tested in the same session (PHASE4.md
tests 11–16): listen-before-talk on (#53), encrypted database (SQLCipher, #65), and the
location privacy + weak-signal changes (#66).

**Thumbnail images in DMs + selectable air rate: built 2026-12-15 on branch
`photo-thumbnails`, waiting for the owner's test** (`docs/PHASE_IMAGES.md`, 2 E220 boards +
2 Android phones; `docs/BENCH_IMAGES.md` for the per-rate bench). DECISIONS #67–#70.

**Competitor fixes 0–10 (RAK3172 driver + 10 fixes): built 2026-12-16 on branch
`competitor-fixes`, waiting for the owner's test** (`docs/PHASE_RAK.md`, 2 RAK3172 boards +
2 Android phones; test 10 re-checks thumbnails on the E220 boards). DECISIONS #71–#81.
Open owner decisions: replace `mobile_scanner` (ML Kit sends usage logs, #81); light sleep
(#80, needs the hardware).

**iPhone thumbnails + first-run tutorial + sent/received times: built 2026-12-16 on branch
`ios-thumbnails-tutorial`, waiting for the owner's iPhone test** (`docs/PHASE_IOS.md`).
DECISIONS #84-#86. iOS uses libwebp from Swift Package Manager (#84).

**Enhance for received thumbnails (offline AI upscaling): built 2026-12-16 on branch
`feature/image-enhancer`, waiting for the owner's phone test.** DECISIONS #87. ESRGAN TFLite
model is downloaded by CI (`tools/fetch_sr_model.sh`), not committed.

**Big update (21 features in 6 phases): built 2026-12-22 on branch `feature/big-update`,
waiting for the owner's phone test** (`docs/PHASE_BIG_UPDATE.md`). DECISIONS #88-#94. Includes
`feature/image-enhancer`. Inbox tools, light mode + glass, chat styles, effects, pins, polls,
disappearing messages, SOS types + private group SOS, profiles, Android widgets. An iPhone test
widget is on `ios-widget-test`. Everyone in a chat needs this version. Do not merge `phase-7`,
`phase-4` or `phase-r1-rak3172-driver`: they conflict.

Order (DECISIONS #9, plus Phases 6b and 6c added by the owner):
1. Phase 2, App UI 1, Phase 5, Phase 6, Phase 6b (all done).
2. Phase 3 (software done; the 3-board relay test in `docs/PHASE3.md` is still worth running).
3. Phase 6c and Phase 4 (built; owner's test pending).
4. Phase 7 next: auto-reconnect, foreground service, store-and-forward, passkey, config.

Still pending:
- The owner says the boards work (2026-12-06); detailed Phase 0/3 results not reported yet.
- The owner's haptics feedback (now on iPhone).

## Hardware facts (do not change)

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

## Build and flash

Everything builds in GitHub Actions. The owner cannot run Flutter or arduino-cli locally.

| What | Workflow | Artifact |
|---|---|---|
| Firmware | `.github/workflows/firmware.yml` | `lorachat-fw-rak3172` (board v2) / `lorachat-fw-e220` (board v1) |
| Android app | `.github/workflows/app.yml` | `lorachat-apk` → `app-release.apk` |
| Tests | `.github/workflows/test.yml` | — (C++ mesh_core tests, simulator smoke, Flutter analyze/test) |

- **Flash:** open https://esptool.spacehuhn.com, connect, and write the merged `.bin` at
  offset **0x0**.
- **Install the app:** download the APK artifact from the Actions run, unzip it, and open it
  on the phone.

Android release signing: repo secrets `ANDROID_KEYSTORE_BASE64` and
`ANDROID_KEYSTORE_PASSWORD`, created once with `tools/make_android_keystore.sh`.
Without them, CI signs with a throwaway debug key, and the new APK won't install over an old
one.

Local commands (in the Codespace / devcontainer):

```bash
# mesh_core unit tests + simulator
cmake -S firmware/tests -B build/tests && cmake --build build/tests && ctest --test-dir build/tests --output-on-failure
cmake -S tools/sim -B build/sim && cmake --build build/sim && ./build/sim/lorachat_sim

# firmware (same as CI): RAK3172 build, then the E220 build
arduino-cli compile --fqbn esp32:esp32:esp32c3:CDCOnBoot=cdc --output-dir build/fw firmware/lorachat_fw
arduino-cli compile --fqbn esp32:esp32:esp32c3:CDCOnBoot=cdc --build-property "compiler.cpp.extra_flags=-DLORACHAT_E220" --output-dir build/fw_e220 firmware/lorachat_fw

# app
cd app && flutter pub get && flutter analyze && flutter test

# web preview (layout/animations; open the forwarded port 8080)
cd app && flutter run -d web-server --web-port 8080 --web-hostname 0.0.0.0

# screenshots for design review (PNG files into /some/dir)
cd app && FLUTTER_ROOT=~/flutter flutter test test_screens --dart-define=SHOTS=/some/dir
```

## iOS sideload testing

CI builds an **unsigned** IPA (`.github/workflows/ios.yml`, DECISIONS #45). No Mac or paid
Apple account is needed.

1. **Get the IPA:** Actions → "iOS app (unsigned)" → latest green run → Artifacts →
   `LoRaChat-ipa`. Unzip it to get `LoRaChat.ipa`.
2. **Install:** on the laptop, open iloader, sign in with your free Apple ID, plug in the
   iPhone, and install `LoRaChat.ipa`. iloader signs it with your Apple ID.
3. **On the iPhone (first time only):**
   - Settings → Privacy & Security → **Developer Mode** → on, then restart and confirm.
   - Settings → General → **VPN & Device Management** → your Apple ID → **Trust**.
4. **7-day expiry:** free-account apps stop opening after 7 days. Re-install (or refresh) with
   iloader to get another 7 days; app data is kept if the bundle ID stays the same.

## Repo layout

```
docs/                      PLAN.md, DECISIONS.md, PHASE0.md, PHASE3.md, PHASE4.md, UI_GUIDELINES.md,
                           PHASE_IMAGES.md + BENCH_IMAGES.md (thumbnails, air rates),
                           PHASE_RAK.md (RAK3172 boards + competitor fixes),
                           PHASE_BIG_UPDATE.md (21 features, phone test)
protocol/                  PROTOCOL.md, vectors.json (Phase 2)
firmware/lorachat_fw/      main sketch + radio drivers (radio_rak3172 default, radio_e220 with -DLORACHAT_E220)
                           + NimBLE phone link + battery (GPIO3, board v2) + serial console incl.
                           `rate`, `power` and `bench` (Arduino-specific)
  src/mesh_core/           pure C++, NO Arduino calls; MeshNode (relay logic, crowd limits, image
                           scheduling), PhoneInbox (frames kept while the phone is away), codecs,
                           radio.h (Radio interface + RadioProfile airtime); radio + clock injected
firmware/phase0_test/      standalone hardware bring-up sketch
firmware/tests/            CMake + doctest host tests for mesh_core
tools/sim/                 20-node simulator built on mesh_core (`--help`; delivery/latency/airtime)
app/                       Flutter app
  lib/theme/               design tokens (colors, motion, haptics, icons, sizes)
  lib/protocol/            frame / BLE / payload codecs
  lib/link/                NodeLink; BleNodeLink (real board, auto-reconnect), SwitchableNodeLink (real/demo), BoardMemory
  lib/demo/                FakeNodeLink + DemoWorld (demo mode, no hardware)
  lib/chat/                ChatStore, ChatService, PayloadCipher seam
  lib/geo/                 GeoPoint / GeoFix, distance + bearing math
  lib/location/            LocationService (GPS, live share, SOS), PositionSource, HeadingSource
  lib/map/                 TileStore (offline map tiles), TilePlan (which tiles to save)
  lib/crypto/              MeshCrypto (PROTOCOL.md §5), Identity, KeyRing, MeshCipher, VerifyCode
  lib/storage/             SecretStore (keys), ChatRepository (SQLCipher SQLite / memory), DatabaseKey
  lib/notify/              MessageNotifier (local notifications + inline reply), UrgentAlerts (repeat until opened)
  lib/scan/                QR decoder (pure Dart zxing2; camera frames, no ML Kit)
  lib/media/               thumbnails: ImageShrinker (WebP via Android channel), chunks, ImageTransfers
                           + ImageEnhancer (ESRGAN TFLite / classic fallback), ThumbnailEnhancements
  lib/profile/             AvatarCode (4 bytes), ProfileService (yours + other people's, QR code)
  lib/home_widgets/        snapshot for the Android widgets (HomeWidgets.kt)
  lib/ui/                  screens + widgets (Map, Find, SOS screens are Phase 6c) (must follow docs/UI_GUIDELINES.md)
.devcontainer/             Codespace setup (Flutter, arduino-cli, CMake)
.github/workflows/         firmware.yml, app.yml, test.yml
tools/                     merge_bin.sh, make_android_keystore.sh, gen_vectors.py, fetch_sr_model.sh,
                           check_offline.sh (CI: no servers/trackers, network only for map download)
```

## Working rules

1. Work one phase at a time, in the order in PLAN.md §10. At the start of each phase, make a
   task list.
2. At the end of each phase: CI green → commit → STOP and give the owner:
   - (a) what was built,
   - (b) exact hardware/phone test steps,
   - (c) what "pass" looks like.

   Wait for their results before starting the next phase. Never claim radio or BLE behaviour
   works; only the owner can test it.
3. Write `protocol/PROTOCOL.md` + `protocol/vectors.json` before any codec code. The C++ and
   Dart codecs must both pass the same golden vectors in CI.
4. `mesh_core` stays free of Arduino calls, so it compiles and tests on Linux and powers
   `tools/sim`.
5. Security (crypto spec: `protocol/PROTOCOL.md` §5; vectors from Python OpenSSL + argon2-cffi):
   - all encryption happens in the app only;
   - the board never handles plaintext DMs or room passwords;
   - use the Dart `cryptography` package + `flutter_secure_storage`;
   - no home-made crypto primitives.
6. Use the libraries in PLAN.md §9 unless one is broken or unmaintained. If you swap one, say
   why.
7. Decisions not covered by the plan:
   - cheap to change later → pick the sensible option and log it in `docs/DECISIONS.md`;
   - expensive to change later → ask the owner first.
8. **Any UI work must follow `docs/UI_GUIDELINES.md`** (tokens in `app/lib/theme/`, Phosphor
   icons only, haptics via `AppHaptics`, `EmptyState` widgets, a reduce-motion fallback, and it
   must still run in the web preview).
9. Owner is a beginner at app development but comfortable with ESP32 and hardware. Be direct
   and concise; explain any new tool or concept in 1–2 sentences.
