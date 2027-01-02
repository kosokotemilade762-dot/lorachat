# AGENTS.md (LoRaChat)

Off-grid BitChat-style messenger: a Flutter app talks over BLE to an ESP32-C3 + LoRa board, and the
boards relay to each other in a flood mesh. **`docs/PLAN.md` is the source of truth** and later
decisions live in `docs/DECISIONS.md`. If something in the plan looks wrong, tell the owner. Never
silently change it.

Stack: Flutter/Dart (`app/`), ESP32-C3 Arduino C++ (`firmware/lorachat_fw/`) with a pure C++ core in
`src/mesh_core/`, host tests in `firmware/tests/`, simulator in `tools/sim/`.

All checks before a PR:

```bash
bash tools/factory/factory_check.sh
(cd app && flutter pub get && flutter analyze && flutter test)
cmake -S firmware/tests -B build/tests && cmake --build build/tests -j && ctest --test-dir build/tests --output-on-failure
```

The simulator limits and the firmware, Android and iPhone builds run in GitHub Actions.

## Read before you start

| When | Read |
|---|---|
| Finding your way around | `docs/REPO_MAP.md`; `docs/FEATURE_MAP.md` for how to reach a screen |
| Choosing what to work on | `docs/STATUS.md` (includes which old branches must not be merged) |
| Touching pins, radio settings or boards | `docs/HARDWARE.md` |
| Building, flashing, signing or installing | `docs/BUILD.md` |
| Touching messages, BLE or crypto | `protocol/PROTOCOL.md` |
| Touching any screen | `docs/UI_GUIDELINES.md` |

## LoRaChat rules

1. **Boundaries**: network code only in the offline-map download and `app/lib/net/relay_socket_io.dart`
   (DECISIONS #135); the firmware never turns WiFi on; `mesh_core` stays free of Arduino calls; no servers
   of ours, telemetry or ML Kit.
2. **Contracts never change silently**: wire format, BLE message ids, database schema, room-key
   settings. Ask the owner, then add a decision entry. Write `PROTOCOL.md` and `vectors.json` before
   any codec code; `vectors.json` comes from `tools/gen_vectors.py`, never by hand. The C++ and Dart
   codecs must pass the same vectors.
3. **Crypto**: `PROTOCOL.md` §5 only, with the `cryptography` package and `flutter_secure_storage`. No
   home-made primitives. All encryption happens in the app; the board never sees plaintext DMs or
   room passwords.
4. **UI**: tokens from `app/lib/theme/`, Phosphor icons, `AppHaptics`, `EmptyState`, a reduce-motion
   fallback, and it must still run in the web preview.
5. **Radio**: packets are 200 bytes at most, with no built-in ACK. E220 and RAK3172 boards can't hear
   each other. Never use GPIO2, GPIO8, GPIO18 or GPIO19, and GPIO9 only as the v2 button.
6. **Libraries**: use the ones in `docs/PLAN.md` §9 unless one is broken or unmaintained.
7. **Never claim radio, BLE or phone behaviour works.** Only the owner can test it.

## Before you write code

- Anything bigger than a one-file bugfix: run **`plan-before-code`** and wait for a yes. No code first.
- Bug: write a failing test that reproduces it, and show it failing.
- Build in **`vertical-slices`**: one thin end-to-end path per PR, verified before the next.

## While you write code

- **Read before you write.** Open a file this session before editing it. Cite `path:line` when you
  claim something about it. Never guess a symbol, path or API.
- **Say what you don't know.** If two explanations fit, say both and test which is true.
- Comment only a non-obvious *why*. No chat narration and no "as requested".
- Stay inside the design's file map. No drive-by refactors.
- If the same fix fails twice, stop and report what is known.
- When about half your context is used, write `docs/HANDOFF.md` and continue in a fresh session.

## Hard rules (CI fails; do not work around them, ask)

- `tools/factory/boundaries.config` is law. Fix the code, not the check.
- No new dependency without an entry in `docs/DECISIONS.md` saying why.
- Never skip, delete or loosen a test, and never suppress a lint finding, to get green.
- No secrets in the repo.

## Verification: no evidence, no "done"

Run **`verify-change`** and paste the actual output as a table: criterion, command or step, actual
result, pass/fail. Mark anything you could not run **NOT VERIFIED**.

## Stop and ask

- Before a change to a data model, protocol, public contract, permission or dependency.
- When a requirement is missing or contradicts the code, the plan or the design.
- When a slice needs more than 10 files.
- Before deleting, rewriting or mass-renaming files you did not create this session.

When someone corrects the same thing twice, run **`slop-to-check`**. Don't add a sentence here.
