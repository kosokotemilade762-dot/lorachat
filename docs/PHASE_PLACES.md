# Places: phone test

**Tested with simulated phones and boards only. Nothing here has run on real phones or over LoRa yet.**
Design: `docs/design/places.md`. DECISIONS #122.

You need two phones with this build, a board each, and the same private room on both. No new firmware.
Stand outside, so GPS works. A third phone (C) with a board is only for test 9.

## Marking

| # | Do this | Pass looks like |
|---|---|---|
| 1 | A: Map → hold a spot on the street map → **Bathroom** → **Mark it** | The icon is on A's map at once and on B's within about 30 s. Both chats say "marked Bathroom on the map". |
| 2 | B: tap the icon | It says who marked it, how long ago, how far and in which direction. |
| 3 | B: **Find**, then walk | The arrow leads you to the spot you held in test 1, give or take the GPS error. |
| 4 | A: Map → **Places** → **Mark where I am** → **Something else**, type a name | It shows on B with that name. In Radar too. |
| 5 | B: tap A's place → **Remove for everyone** | It goes on A within about 30 s. A's chat says who did it. |
| 6 | A: Map → **Places** → Removed lately → **Put back** | It is back on both. |

## Catching up

| # | Do this | Pass looks like |
|---|---|---|
| 7 | Turn B's board off. A marks **Water** and removes the bathroom. Wait 1 minute, turn B's board on | Within about 1 minute of connecting B has the water and no bathroom. If B was connected less than 10 minutes before, it can take up to 10 minutes. |
| 8 | Turn A's board off, mark **Exit**, turn it on again | A says "Saved on your phone". B gets it within about 1 minute of A connecting. |
| 9 | C connects to its board, then scans the room's invite | C has every place within about 2 minutes. |
| 10 | Close both apps and open them again | All places are still there. |

## Meet-ups

| # | Do this | Pass looks like |
|---|---|---|
| 11 | Lock B. A: mark a **Meet-up**, time about 13 minutes from now | B gets one notification with the name and the time. |
| 12 | Wait, both phones locked | Both say "Meet-up in 10 minutes" about 3 minutes later. |
| 13 | A: mark another one 13 minutes ahead. When B got the notification, A removes it. Check that it's gone on B | No reminder on either phone. |
| 14 | B mutes the chat, A marks a third one | B stays quiet, but the place is on the map. |

**Success number:** mark 20 places on A, one every 30 s or so. At least 19 are on B within 60 s each.

Please write down: phone models, how long tests 1, 7 and 9 took, and whether the reminder came on time on the
iPhone and on Android.

## Known limits

- Everyone in the group needs this version. Older apps don't show places.
- With LoRaChat closed, an Android phone may show the reminder some minutes late, and not at all if it was
  restarted in between. A meet-up less than 10 minutes away gets no reminder.
- 30 places per group. The last 15 removals are remembered: somebody who was away for longer than that can
  bring a removed place back.
- Any member can fake who marked a place. They can already mark and remove everything.
- Not in private chats, and a place can't be moved: remove it and mark it again.
