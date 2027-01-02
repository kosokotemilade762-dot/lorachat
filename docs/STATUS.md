# Project status

What is built, and what is still waiting for a test. Update this at the end of each phase.

## Now

**Everything current is on `main`** (merged 2026-12-26 at the owner's request, before the phone and
board tests). Start new work from `main`, and audit `main`. The branch names below only say where
something was built. Not merged, on purpose:

- `phase-4`, `phase-7`, `phase-r1-rak3172-driver`, `phase4-ble-bridge`: older versions of what `main`
  has; they conflict with it and use the same BLE ids for other things. Everything worth keeping was
  rebuilt on `main` (#115-#117). Only there: feedback to a Google Sheet (breaks the offline rule).
- `ios-widget-test` (an experiment) and `review/*` (copies made for a review).

The newest feature work is the **big update**, waiting for the owner's phone test
(`docs/PHASE_BIG_UPDATE.md`). The earlier hardware and phone tests below are also still open.

On top of it: the **workflow rewrite** (built 2026-12-23, DECISIONS #101-#103), pull requests 7 to 18,
each based on the one before. Large files are split and nothing should look or act differently.
Pull request 18 contains all of it, so one phone test of its build covers both. Not tested on a
phone or board.

**Bluetooth mode, slices 1 to 4** (phones talk with no board; ask first; location and SOS; hops): built
2026-12-24 and 25 on top of pull request 18, waiting for the owner's test with an Android phone, an
iPhone and a board (`docs/PHASE_BLUETOOTH.md`). DECISIONS #104-#107. Slices 5 to 7 are in `docs/design/bluetooth-phone-mesh.md`.

**Security fixes** (review of 2026-12-25, 8 items): built 2026-12-25 on branch `security-fixes`, on top
of Bluetooth slice 3, waiting for the owner's test (`docs/PHASE_SECURITY.md`). DECISIONS #108-#111. New
firmware **and** a new app on every phone: older versions don't show the new SOS.

**Audit fixes** (second audit, 2026-12-26, run on the old `main`): built 2026-12-26 on branch
`audit-fixes`, which joins `security-fixes` with `feature/big-update` (Bluetooth slice 4 and the QR fix
included). DECISIONS #112-#114. Test it with `docs/PHASE_SECURITY.md`, tests 1 to 19.

**From the old branches** (board names, iPhone reconnect in the background, Android stays connected
with the screen off): built 2026-12-26, waiting for the owner's test (`docs/PHASE_OLD_BRANCHES.md`).
DECISIONS #115-#117. Board names need firmware 0.7.0.

**Hybrid mesh** (Bluetooth and LoRa as one network, group location lists, Find on request, couriers): built
2026-12-27, reviewed by CodeRabbit (pull requests 22 to 28), merged to `main` 2026-12-28 at the owner's request.
**Not run on real phones or boards yet:** next is the owner's test, `docs/PHASE_BLUETOOTH.md` tests 1 to 6 and
then `docs/PHASE_HYBRID.md`. Design: `docs/design/hybrid-mesh.md`, DECISIONS #118 and #119. Everyone must update
the app; no new firmware.

**Third audit** (2026-12-28, run on `6201f47`): fixes for F1-F7, F9, F12 and F13 merged 2027-01-01 (#30, #31). App only, no wire change. DECISIONS #120 and #121. Test
with `docs/PHASE_SECURITY.md`, tests 20 to 25. Waiting for the owner's decision: F8, F10, F14 and one identity key.

**Places** (marks on the map for a group, meet-ups): merged 2027-01-01 (#38). Next is the phone test, `docs/PHASE_PLACES.md`. Design:
`docs/design/places.md`, DECISIONS #122. Everyone in a group must update the app; no new firmware.

**Missed messages, no public chat, photos over Bluetooth:** merged 2027-01-01 (#39 to #65). Next is the phone test, `docs/PHASE_HISTORY.md`,
after tests 1 to 6 of `docs/PHASE_BLUETOOTH.md`. Design: `docs/design/missed-messages.md`, DECISIONS #123 to #134. Everyone
must update the app; the relay cache needs firmware 0.8.0.

**Messages over the internet, and one phone with signal for the group:** built 2027-01-01. Next is the phone test,
`docs/PHASE_INTERNET.md`. Design: `docs/design/internet-bridge.md`, DECISIONS #135 to #138. Everyone must update the app; no new
firmware. This ended the "offline only" rule.

## History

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
The QR scanner swap is done (#82). Open owner decision: light sleep (#80, needs the hardware).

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
4. Phase 7, partly built: auto-reconnect and frames kept while the phone is away are in.
   The foreground service is in (#117). (The passkey became pairing, #108.)

Still pending:
- The owner says the boards work (2026-12-06); detailed Phase 0/3 results not reported yet.
- The owner's haptics feedback (now on iPhone).
