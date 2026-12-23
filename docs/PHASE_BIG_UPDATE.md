# Big update: 21 features, phone test

**Built in CI only. Nothing here has run on a real phone or over a real radio yet.**
Branch `feature/big-update`, app 0.6.0. DECISIONS #88–#94.

## Before you start

- **2 phones and 2 boards of the same kind.** A 3rd phone helps for polls and the group SOS.
- **Install the same version on every phone.** Older apps don't show effects, timers, pins or
  polls.
- Get the app from Actions, branch `feature/big-update`: "Android app" → `lorachat-apk`, or
  "iOS app (unsigned)" → `LoRaChat-ipa`.
- **The database is upgraded on first start.** To go back to an older version you have to
  uninstall the app, which deletes your chats. Try it on a test phone first.
- **Flash both boards too** (changed on 2026-12-22, #99). From Actions → "Firmware":
  `lorachat-fw-rak3172` (board v2) or `lorachat-fw-e220` (board v1), offset 0x0.
- No second phone? Use **Board → Use the demo board**. The demo people vote, answer an SOS and
  have profiles. Room `#crew`, password `backstage`.

## Tests

### Inbox and look (one phone is enough)

| # | Do this | Pass looks like |
|---|---|---|
| 1 | Update over your old version | Your chats, rooms and contacts are still there. |
| 2 | Hold a chat → **Pin to the top**. Drag pins around | It sits in a grid at the top, in your order. |
| 3 | Search for a word from an old message, tap the result | The chat opens at that message and highlights it. |
| 4 | Hold a chat → **Folders** → make one | A tab shows only that folder's chats. |
| 5 | Hold a chat → **Mute** → 1 hour. Get a message there | No sound or vibration. The badge is grey. |
| 6 | Hold a message → **Delete** | Gone here, still on the other phone. |
| 7 | Settings → **Dark and light mode** → Light | Everything is readable on every screen, also outside in the sun. |
| 8 | Scroll a long chat with the glass bars | It stays smooth. If not, turn on **Reduce glass** and tell me which phone. |
| 9 | Chat options → **Chat style**: color, background, photo | Only that chat changes. |

### Over the radio (two phones)

| # | Do this | Pass looks like |
|---|---|---|
| 10 | Hold **Send**, try each effect | It plays once on the other phone, with a fitting vibration. **Replay** plays it again. |
| 11 | Send **Hidden until tapped** with the other phone locked | The notification says "Hidden message", not the text. |
| 12 | Hold a message → **Pin** | It shows at the top on both phones. Unpin on the other phone: gone on both. |
| 13 | Chat options → **Disappearing messages** → 5 minutes. Send one, don't open it for 6 minutes | It is still there when you open it, and goes away 5 minutes after that. |
| 14 | Close the app before the 5 minutes are over, open it later | The message is gone. |
| 15 | In a private room: bar chart button → send a poll, vote on both, **Close poll** | Both see the votes with names, then the same final result. |
| 16 | Block the other phone, let it send a message, then an SOS | No message. The SOS does show. |

### SOS (tell people around you first)

| # | Do this | Pass looks like |
|---|---|---|
| 17 | Phone A: map → hold SOS 3 s. Phone B locked, in a pocket | B lights up with a red full screen and keeps buzzing until **I see it**. iPhone: repeated notifications. |
| 18 | A: tap **Medical** | B shows "SOS · MEDICAL" within a few seconds. |
| 19 | Private room → Chat options → **SOS to this group** → hold | Only members get the alarm. A sees "Seen by …". |
| 20 | Turn A's board off, start an SOS, turn it on again | A says "Nobody has been alerted yet", then sends by itself once connected. |
| 21 | A: **I'm safe** | B's alarm and banner go away within about 15 s. |

### Profiles and widgets

| # | Do this | Pass looks like |
|---|---|---|
| 22 | Settings → **My profile**: avatar, picture (move and zoom), bio | The picture is round and the right way up. |
| 23 | Scan each other's code (People tab) | Within about a minute both have the other's picture and bio. |
| 24 | A third phone that didn't scan | It sees a drawn avatar, no picture or bio. |
| 25 | Tap a name | Profile page. With no photos you see both avatars at a show; after sending some, a collage. |
| 26 | Android: Settings → **Home Screen widgets** → add all four | They show names and counts. Tapping opens the right place. The SOS widget only opens the hold button. |
| 27 | Turn the board off | The board widget changes within a few seconds while the app runs. |

### After the code review (2026-12-22)

| # | Do this | Pass looks like |
|---|---|---|
| 28 | Android: lock phone B with a PIN, send an SOS from A, tap **I see it** on B | B goes back to its lock screen. You can't reach the chats without the PIN. |
| 29 | Map → find a friend, turn the phone on its side | The arrow keeps pointing at the friend (Android and iPhone). |
| 30 | Android: turn message text on the widgets off | The text leaves the Home Screen at once. |
| 31 | RAK3172 boards: send 10 messages | None says "failed" if it arrived on the other phone. |
| 32 | Save a map on WiFi, turn on airplane mode, open the map | Streets and street names still show. |

**Pass overall:** 1–32. The ones that matter most: **1** (no lost chats), **13–14**
(messages really go away) and **17–21** (SOS).

## iPhone widget test (separate)

Branch `ios-widget-test` has one tiny widget, only to find out whether iloader and a free Apple
ID can install an app with a widget. Install its `LoRaChat-ipa`, then hold the Home Screen →
**+** → LoRaChat. Tell me: did it install, and does the widget show? If it doesn't install, just
put the normal IPA back.

## Not in this update

- Board names, the passkey lock and in-app feedback from the old branches. In-app feedback
  would need the internet, which breaks the offline rule: your call.
- Higher radio priority for a private SOS (needs new firmware): your call.
