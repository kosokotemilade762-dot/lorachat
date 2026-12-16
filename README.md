# LoRaChat

An off-grid messenger. A phone app talks over Bluetooth to a small LoRa board, and the
boards relay messages to each other in a mesh: no mobile network, no WiFi and no internet
needed.

- **Boards:** ESP32-C3 + RAK3172 ("LoRa Node v2.0", the default build) or ESP32-C3 + E220-900T22D
  (board v1). The two radios can't hear each other: use the same kind on every board.
- **App:** Flutter, Android first; iOS by sideloading.

## Offline by design

- No server, no account, no analytics, no ads and no crash reporting. Your name, keys and
  messages stay on your phone (encrypted database). Boards relay encrypted frames and never see
  message text.
- It works in airplane mode, as long as Bluetooth is on.
- **The one exception is the map.** On the Map tab, the download button saves map tiles from
  OpenStreetMap so the map works offline later. It only goes online when you tap it. Browsing
  the map shows saved tiles only.
- CI enforces this (`tools/check_offline.sh`):
  - no tracking or cloud packages;
  - network code only in the map download;
  - no extra network permissions on Android;
  - no WiFi in the firmware.
- **Known gap:** the QR scanner library (Google ML Kit, used by `mobile_scanner`) may send
  anonymous usage logs to Google when the phone is online (DECISIONS #81).

## Get the builds

Everything builds in GitHub Actions. Open the repo's **Actions** tab, pick the latest green
run of a workflow, and download its artifact from the **Artifacts** section at the bottom.

| What | Workflow | Artifact |
|---|---|---|
| Board v2 firmware (RAK3172) | Firmware | `lorachat-fw-rak3172` |
| Board v1 firmware (E220) | Firmware | `lorachat-fw-e220` |
| Android app | Android app | `lorachat-apk` → `app-release.apk` |
| iPhone app (unsigned) | iOS app (unsigned) | `LoRaChat-ipa` |

## Flash a board

1. Unzip the firmware artifact to get the merged `.bin`.
2. Open https://esptool.spacehuhn.com in Chrome or Edge and plug in the board over USB.
3. Click **Connect** and pick the board's port.
4. Write the `.bin` at offset **0x0**.
5. Unplug and replug the board. A serial monitor at 115200 baud shows `=== LoRaChat node ...`.
   Type `help` for console commands.

## Install the app

**Android (sideload):**
1. Unzip `lorachat-apk` and copy `app-release.apk` to the phone.
2. Open it and allow "install unknown apps" for your file manager when asked.

Updates install over the old app only if CI signs with the repo's release key. The release
key comes from the `ANDROID_KEYSTORE_BASE64` and `ANDROID_KEYSTORE_PASSWORD` secrets, made once
with `tools/make_android_keystore.sh`.

**iPhone (free Apple ID, 7-day sideload):**
1. Install `LoRaChat.ipa` with iloader.
2. Turn on Developer Mode and trust your Apple ID on the phone.

Full steps are in [CLAUDE.md](CLAUDE.md) under "iOS sideload testing".

## First run

1. Open the app. You get a random nickname; change it if you like.
2. Tap **Find my board**, allow Bluetooth, then tap your board.
3. You're in **#mesh**, the open group chat for everyone nearby.

Private rooms are shared by QR code: in a room, tap the QR button and let a friend scan it.

## Build locally (optional)

```bash
# mesh_core unit tests and the 20/50-node simulator
cmake -S firmware/tests -B build/tests && cmake --build build/tests && ctest --test-dir build/tests
cmake -S tools/sim -B build/sim && cmake --build build/sim && ./build/sim/lorachat_sim --help

# firmware: RAK3172 (default), then E220
arduino-cli compile --fqbn esp32:esp32:esp32c3:CDCOnBoot=cdc firmware/lorachat_fw
arduino-cli compile --fqbn esp32:esp32:esp32c3:CDCOnBoot=cdc \
  --build-property "compiler.cpp.extra_flags=-DLORACHAT_E220" firmware/lorachat_fw

# app
cd app && flutter pub get && flutter analyze && flutter test
```

## Docs

- [docs/PLAN.md](docs/PLAN.md): the plan (source of truth)
- [protocol/PROTOCOL.md](protocol/PROTOCOL.md): the radio, BLE and crypto wire formats, with
  golden vectors in `protocol/vectors.json`. The C++ and Dart codecs both pass them in CI.
- [docs/DECISIONS.md](docs/DECISIONS.md): decisions made along the way
- [docs/PHASE4.md](docs/PHASE4.md), [docs/PHASE_IMAGES.md](docs/PHASE_IMAGES.md),
  [docs/PHASE_RAK.md](docs/PHASE_RAK.md): hardware test steps
