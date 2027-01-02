# Repo layout

```
docs/                      PLAN.md, DECISIONS.md, STATUS.md (what is built and tested), BUILD.md, HARDWARE.md,
                           FEATURE_MAP.md, GLOSSARY.md, EXTERNAL.md, factory/ (agent workflow), PHASE0.md, PHASE3.md, PHASE4.md, UI_GUIDELINES.md,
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
  lib/link/                NodeLink; BleNodeLink (real board, auto-reconnect), PhoneMeshLink (Bluetooth mode,
                           no board), SwitchableNodeLink (real/demo, and phones next to it), PhoneOffer (when to
                           ask), BoardMemory, setBoardName, BackgroundKeeper (Android: BoardLinkService.kt)
  lib/demo/                FakeNodeLink + DemoWorld (demo mode, no hardware)
  lib/chat/                ChatStore (parts in store/), ChatService (parts in service/), models/ (one file
                           per subject). Import chat_store.dart, chat_service.dart, models.dart, not the parts
  lib/geo/                 GeoPoint / GeoFix, distance + bearing math
  lib/location/            LocationService (GPS, live share, SOS), PositionSource, HeadingSource
  lib/net/                 InternetLink (mailboxes on public relays), RelayPool, RelaySocket (the only connection),
                           NostrEvent. What goes there and what crosses to LoRa: lib/chat/service/internet.dart
  lib/map/                 TileStore (offline map tiles), TilePlan (which tiles to save)
  lib/crypto/              MeshCrypto (PROTOCOL.md §5), Identity, KeyRing, PayloadCipher (seam) and MeshCipher, VerifyCode
  lib/storage/             SecretStore (keys), ChatRepository (SQLCipher SQLite / memory), DatabaseKey
  lib/notify/              MessageNotifier (local notifications + inline reply), UrgentAlerts (repeat until opened)
  lib/scan/                QR decoder (pure Dart zxing2; camera frames, no ML Kit)
  lib/media/               thumbnails: ImageShrinker (WebP via Android channel), chunks, ImageTransfers
                           + ImageEnhancer (ESRGAN TFLite / classic fallback), ThumbnailEnhancements
  lib/profile/             AvatarCode (4 bytes), ProfileService (yours + other people's, QR code)
  lib/home_widgets/        snapshot for the Android widgets (HomeWidgets.kt)
  lib/ui/                  screens + widgets (Map, Find, SOS screens are Phase 6c) (must follow docs/UI_GUIDELINES.md)
.devcontainer/             Codespace setup (Flutter, arduino-cli, CMake)
.github/workflows/         firmware.yml, app.yml, ios.yml, screenshots.yml, test.yml, factory.yml,
                           relays.yml (by hand: do the real internet relays still work?)
tools/                     merge_bin.sh, make_android_keystore.sh, gen_vectors.py, fetch_sr_model.sh,
                           check_offline.sh (CI: no trackers, network only for map download and relays),
                           factory/ (checks that run on every pull request)
```
