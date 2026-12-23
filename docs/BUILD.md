# Build, flash and install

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
