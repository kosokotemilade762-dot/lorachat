# Security fixes: hardware and phone test

**Tested on a computer only: the board logic, and the app logic without its screens. Nothing here has run
on a board or phone yet.** DECISIONS #108 to #114.

You need two boards of the same kind and two phones, **all updated**. Older apps don't show the new SOS.
Flash first: `lorachat-fw-rak3172` (v2) or `lorachat-fw-e220` (v1), offset 0x0. Then the app.

**SOS tests: away from other LoRaChat users.** They get a real alarm.

## Pairing

| # | Do this | Pass looks like |
|---|---|---|
| 1 | Phone A: connect to board A | The phone asks to pair. Say yes. Messages work. |
| 2 | Close the app on A, open it again. Then walk away and back | It reconnects by itself, without a question. |
| 3 | Phone B: try board A (disconnect A first) | B doesn't get in. After two tries the Board tab says it needs to pair. |
| 4 | Hold BOOT on board A for 3 s (v2: the green LED blinks), then try with B again | B pairs and works. |
| 5 | Switch board A off and on, connect with A | It still knows A. |
| 6 | Pair phone B with board B and disconnect it from board A | Both phones on their own board. |

Do 1 to 5 with the iPhone as well. **If a phone can't pair:** remove the board in the phone's Bluetooth
settings and try again. If that fails, connect the board by USB, type `lock off`, and tell me the phone
model and what `ble` prints. `lock on` turns it back on.

## Messages and SOS

| # | Do this | Pass looks like |
|---|---|---|
| 7 | Send 20 DMs each way, and messages in a group | All arrive, no yellow warnings. |
| 8 | Scan each other's codes again (People) | Verified, on both phones. |
| 9 | Start an SOS on A | B alarms. Within a few seconds it does **not** say "not confirmed". |
| 10 | "I'm safe" on A | B's alarm ends. |
| 11 | The same with an SOS to a group | The same, and A sees that B has seen it. |
| 12 | Move phone B to board A (hold BOOT), send a DM from B to A's old chat | It arrives, and answers go to the right place. |
| 13 | Make a room `test` on A with password `one`; on B with password `two`. Show B's invite code to A | A asks before replacing the room. Cancel keeps A's messages. |

## Second audit (DECISIONS #112 to #114)

| # | Do this | Pass looks like |
|---|---|---|
| 14 | Send 5 messages in a group with the other board close by | "Heard by 1" on each, as before |
| 15 | Phone B away from its board. Send it 3 DMs, then about 40 messages in a group. Reconnect B | All 3 DMs are there; the oldest group ones may be missing |
| 16 | Settings → Notifications → Hide message text on. Lock the phone and get a DM | It says who wrote, not what. An SOS still shows in full |
| 17 | Android: Settings → Privacy → Block screenshots on | A screenshot is refused and the app switcher shows a blank card. Off again: both work |
| 18 | Join a room with a 5-letter password | A warning under the password, and you can still join |
| 19 | Map: save an area while online, then look at it in airplane mode | The map shows |

## Third audit (DECISIONS #120 and #121)

App only, no new firmware. Both phones need the new version.

| # | Do this | Pass looks like |
|---|---|---|
| 20 | People → Scan a code, both ways | Verified, no question about their phone |
| 21 | Start an SOS on A, then "I'm safe", then a new SOS right away | B alarms, stops, and alarms again (the second time it may take up to a minute) |
| 22 | In a group: pin a message, unpin it on the other phone, vote in a poll, change the disappearing timer | Both phones show the same |
| 23 | Change your picture and bio on A. A sends them when it next hears B, and at most once an hour: allow an hour and 10 minutes | B shows the new ones |
| 24 | (needs a third phone) Bluetooth mode: phone C without a board next to B with one. Wait a minute | C sees who is on LoRa, and messages cross as in `docs/PHASE_HYBRID.md` |
| 25 | People → a friend → Remove verification (the next button only shows then) → Compare fingerprints, and My code on the other phone | Both keys match on both screens. Scan the code again afterwards |

**Pass overall:** 1 to 25. The ones that matter most: **1, 2 and 5** (you can always get into your own
board) and **9 to 11**.
