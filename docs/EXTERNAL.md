# What lives outside the repo

Names and places only. Never put a secret value here.

| Thing | Used for | Where |
|---|---|---|
| `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD` | Signing the Android app | GitHub repo secrets, made with `tools/make_android_keystore.sh` (`docs/BUILD.md`) |
| OpenFreeMap | Map tiles, only when the user saves an area | `app/lib/map/`; no account or key (DECISIONS #96) |
| Image model file | "Enhance" on thumbnails | Downloaded by `tools/fetch_sr_model.sh` during the build, not committed (DECISIONS #87) |
| ESP32 core and NimBLE library | Firmware builds | Versions pinned in `.github/workflows/firmware.yml` |
| Boards and phones | Hardware tests | With the owner (`docs/HARDWARE.md`) |

The app itself has no server, account or API key.
