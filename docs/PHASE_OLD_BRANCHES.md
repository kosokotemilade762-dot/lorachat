# Board names and background connection: hardware and phone test

**Tested on a computer only.** DECISIONS #115 to #117. Flash firmware **0.7.0** first (`info` on the USB
console shows the version), then install the app 0.7.0. You need 2 boards, an Android phone and an iPhone.

## Board names

| # | Do this | Pass looks like |
|---|---|---|
| 1 | Connect board A. Board tab → **Name this board** → Save | The Board tab and the bar at the top show the name |
| 2 | Turn board A off and on | It reconnects and still has its name |
| 3 | Disconnect. On the other phone: Board tab → Pair board | The list shows the name. (An iPhone may show the old one for a while: it remembers names.) |
| 4 | Connect again → **Rename** → leave it empty → Save | It is `LoRaChat-XXXX` again |

## Screen off, Android

| # | Do this | Pass looks like |
|---|---|---|
| 5 | Connect the board and lock the phone for 10 min. Then send it a DM | The DM arrives with the screen off. A small "Connected to …" notification shows meanwhile |
| 6 | Phone still locked: board off for 2 min, then on. Wait 1 min and send a DM | The DM arrives without touching the phone |
| 7 | Tap **Disconnect** | The small notification goes away |
| 8 | Settings → Notifications → Stay connected in the background: off, then on | The small notification goes and comes back |
| 9 | Turn the board off and leave the phone locked for 35 min | The small notification is gone. Open LoRaChat: it is back |
| 10 | Lock it for 1 hour with the board connected. Note the battery before and after, then once more with the switch off | Tell me both numbers |

## Background, iPhone

| # | Do this | Pass looks like |
|---|---|---|
| 11 | Connect the board, go to the Home Screen, lock the phone. Board off for 5 min, then on. Wait 1 min and send a DM | The DM arrives without opening LoRaChat |
| 12 | The same with the board off for 1 hour | The same |

**Pass overall:** 1 to 9, 11 and 12. If 6 fails, tell me the phone's model: some brands (Samsung, Xiaomi)
stop apps anyway unless the app's battery setting is "Unrestricted".

**Can't work:** after you swipe LoRaChat away, on both phones.
