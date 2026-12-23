# iPhone thumbnails, tutorial and send/receive times: test

**Goal:** an iPhone can send and receive thumbnails; every received message shows when it was
sent and when it arrived; a new install starts with a tutorial. DECISIONS #84-#86.

Built in CI only: **not tested on a real iPhone yet**. Nothing here has been run on a phone.

## What you need

- The iPhone IPA from this branch: Actions → "iOS app (unsigned)" → `LoRaChat-ipa`, installed
  with iloader (see docs/BUILD.md "iOS sideload testing").
- A second phone (Android or iPhone) and two boards of the same kind (RAK3172 or E220; both
  on the same air rate), paired as in PHASE4.md.

## Tests

| # | Do this | Pass looks like |
|---|---|---|
| 1 | **Fresh install** (delete the app first): open it | The tutorial opens, "Chat with no signal", with dots at the bottom. |
| 2 | Tap **Next** through all 8 pages, then **Get started** | Each page changes; "Back" returns; the last page has no Skip. Then the nickname screen ("Hi! People nearby will see you as") appears. |
| 3 | Delete and reinstall again; this time tap **Skip** on page 1 | You go straight to the nickname screen. Closing and reopening the app does **not** show the tutorial again. |
| 4 | Settings → Help → **Replay the intro tutorial** | The tutorial opens again; **Close** or **Done** returns to Settings. |
| 5 | Existing install (nickname already set), update the app | No tutorial appears by itself. |
| 6 | iPhone: open a DM → picture button | The iOS photo picker opens (no permission prompt). Pick a photo. |
| 7 | The sheet | It shows a small thumbnail and "Thumbnail · N B · K packets · ~X s". N must be 900 or less. |
| 8 | Tap **Send thumbnail** | Same as Android: the picture in your bubble, then a check when the other phone ACKs. |
| 9 | Other phone taps **Tap to load** | The ring fills and the picture appears (same as PHASE_IMAGES tests 5-6). |
| 10 | Other phone sends a thumbnail to the iPhone; tap **Tap to load** on the iPhone | It loads on the iPhone. |
| 11 | Pick a portrait photo, a landscape photo and a photo taken sideways | The thumbnail is the right way up in each case (orientation). |
| 12 | A photo with transparency (a PNG screenshot) | It sends, on a white background (no black box). |
| 13 | Send the iPhone a text from the other phone | Under the message you see "sent HH:MM · received HH:MM" (the same minute when it arrived at once). |
| 14 | Turn the board off for 3 minutes, send a DM to it, turn on | The late message says "delayed · sent … · received …" in amber. |
| 15 | Same on the thumbnail bubble and an urgent message | The same two-time line is under them. |

**Pass overall:** 1-5 (tutorial), 6-12 (iPhone thumbnails), 13-15 (times).

If the iOS build fails or the picture button says it can't send: send me the failing Actions step.
