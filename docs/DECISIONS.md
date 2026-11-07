# Decisions log

Small decisions not covered by `docs/PLAN.md`. They are cheap to change later unless noted.
Newest last.

| # | Date | Phase | Decision | Why |
|---|---|---|---|---|
| 1 | 2026-11-07 | 1 | `mesh_core` lives at `firmware/lorachat_fw/src/mesh_core/` (in PLAN §11). | arduino-cli only compiles sketch subfolders that are under `src/`. |
| 2 | 2026-11-07 | 1 | Node ID uses the **base (eFuse) MAC** from `ESP.getEfuseMac()`. Node ID = `mac[4] << 8 \| mac[5]`. | This is the factory MAC and equals the Wi-Fi STA MAC. The BLE MAC is base + 2, so the ID will *not* match the last bytes of the BLE address shown in phone scanners. |
| 3 | 2026-11-07 | 1 | Android application ID `io.github.kosokotemilade762.lorachat`. **Expensive to change later**: a new ID installs as a separate app. | Unique and tied to the owner's GitHub account. |
| 4 | 2026-11-07 | 1 | Pinned toolchain: esp32 core 2.0.17 (the last 2.0.x), NimBLE-Arduino 1.4.3, Flutter 3.47.9, JDK 17. | Reproducible builds. Bump them on purpose, in one place per workflow. |
| 5 | 2026-11-07 | 1 | Release signing uses 2 secrets: `ANDROID_KEYSTORE_BASE64` and `ANDROID_KEYSTORE_PASSWORD`. The alias is fixed (`lorachat`) and the key password equals the store password. If the secrets are missing, the build falls back to the debug key with a CI warning. | Fewest secrets for the owner to paste. The Codespace token can't set secrets (HTTP 403). |
| 6 | 2026-11-07 | 1 | Merged image is made with the core's bundled `esptool.py merge_bin`: `--flash_mode dio --flash_freq 80m --flash_size 4MB`, offsets 0x0 / 0x8000 / 0xE000 / 0x10000 (`tools/merge_bin.sh`). | Same values as the core's own upload command for esp32c3. |
| 7 | 2026-11-07 | 0 | The Phase 0 sketch writes the config with `C0` (saved to E220 flash), not `C2` (temporary). | The config is fixed, so it may as well persist across power cycles. |
| 8 | 2026-11-07 | 1 | doctest is fetched with `CMAKE_POLICY_VERSION_MINIMUM=3.5`. | doctest 2.4.11 declares an old CMake minimum that CMake 4.x rejects. |
