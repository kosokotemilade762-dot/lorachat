# Internet, and one phone with signal for the group: phone test

**Tested with simulated phones, boards and relays, and the real relays from a computer. Nothing here has run on real phones or boards
yet.** Design: `docs/design/internet-bridge.md`. DECISIONS #135 to #138.

You need an Android phone (**A**) and an iPhone (**B**) with this build, both in one group with a password, and you have written to
each other. Tests 8 to 13 need a board for each, and a third phone (**C**) for 8 to 12. Get the app from the newest "Android app" and "iOS app (unsigned)"
runs on `main`, and install it over the old one. No new firmware.

"No signal" means: airplane mode on, then Bluetooth on again.

## Both have internet, no boards

Switch the boards off, and keep the phones **in different buildings** or switch "Bluetooth mode" off, or they use Bluetooth.

| # | Do this | Pass looks like |
|---|---|---|
| 1 | Open the app after the update | A card says LoRaChat uses the internet too. Tap **OK**. The top line says "No board · internet" within 15 s |
| 2 | A sends B 10 DMs, B sends A 10 | All 20 arrive within 10 s each, once, and say "Delivered". **Note the slowest** |
| 3 | 5 messages in the group, a reaction, a poll with a vote | The same on both phones |
| 4 | B: airplane mode. A sends 3 DMs and 5 group messages. Wait 10 minutes, airplane mode off, open the app | A's say "on the internet" meanwhile. B gets all 8 in order, one quiet notification for the group, and A's DMs turn to "Delivered" |
| 5 | Group → Chat options → **Radio only** on A. Write in the group on both | The composer is off on A, and nothing from B comes in. Turn it off again |
| 6 | Settings → **Use the internet** off on A. Send from B | Nothing arrives. Switch it on: it does |
| 7 | A on mobile data with the screen off for 30 minutes, with a board connected. Send from B | Android: it arrives. **Note the battery before and after an hour.** iPhone: only once the app is opened, that is expected |

## One phone with signal helps

**A**: board on, **no signal**. **C**: board on, internet on, next to or in LoRa range of A, but phones out of Bluetooth range of each other (100 m). **B**: no
board, internet on.

| # | Do this | Pass looks like |
|---|---|---|
| 8 | A writes in the group. Then B writes in the group | Both arrive within 30 s, once. B's shows B's name on A, without a warning |
| 9 | A sends B 10 DMs, B sends A 10 | At least 19 of 20 "Delivered" within 30 s. C sees none of them. A's chat with B says "through C" |
| 10 | C: **Help friends without signal** off. A and B write | Nothing crosses. Switch it on again |
| 11 | C: no signal for 10 minutes. B writes 5 in the group. C gets signal back | C gets the 5. A doesn't get the old ones by radio; "Get the last 5" on A brings them |
| 12 | C walks away or switches off. A sends B a DM | Within about 2 minutes: "failed", not "Delivered" |
| 13 | **A real alarm, away from other users:** B: group → Chat options → SOS to this group | A and C alarm within 10 s. "I'm safe" ends it on both |

Please write down: phone models, the slowest DM in tests 2 and 9, the battery in test 7, and anything odd.
