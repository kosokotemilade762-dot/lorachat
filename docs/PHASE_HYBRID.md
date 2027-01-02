# Hybrid mesh: phone test

**Tested with simulated phones and boards only. Nothing here has run over real Bluetooth or LoRa yet.**
Design: `docs/design/hybrid-mesh.md`. DECISIONS #118 and #119.

**First do tests 1 to 6 of `docs/PHASE_BLUETOOTH.md`.** If plain Bluetooth mode has a fault, nothing here
can work, and it is much easier to find there.

You need three phones and two boards. **A** has no board. **B** and **C** each have one. Every phone needs
this build: older apps don't understand the new messages. No new firmware. Keep the apps open and on
screen. **C must be out of Bluetooth range of both A and B**: at least 100 m away, or a few walls. To check,
turn on Bluetooth mode on C for a minute: it must not find A or B. Then turn it off again. Otherwise messages take the short way and the test proves nothing.

With two phones and two boards you can still do tests 1 to 4 if somebody lends you a phone for C.

## Through a friend's board

| # | Do this | Pass looks like |
|---|---|---|
| 1 | B and C connect to their boards. A: Board → **Bluetooth mode**. Put A next to B. Wait 2 minutes | A's bar says "1 phone nearby · LoRa through" and B's name. A sees C in People, and C sees A. |
| 2 | Send 50 DMs from A to C, and 50 back, about one every 15 s | At least 48 of 50 each way show delivered within 30 s, and none shows twice. B sees none of them. (Short of time: 10 each way, all delivered.) |
| 3 | Send a message in one group from A, and one from C | Both are on all three phones, once each. |
| 4 | B: Settings → turn off **Help nearby phones reach LoRa**. Send a group message from A | It is on B, not on C. A's bar can keep saying "LoRa through" for up to 15 minutes. Turn the switch on again. |

## Location

All three join the same private group.

| # | Do this | Pass looks like |
|---|---|---|
| 5 | A shares live in the group and walks around near B (30 m or more) | A's pin moves on C every 2 to 3 minutes. Tapped, it says "via" and B's name. |
| 6 | A stands still for 10 minutes | C's pin stays, with an age of about 5 minutes at most. |
| 7 | C opens **Find** on A | A's position gets newer about every 20 s, for 5 minutes. |

## SOS: only with your own test phones, away from other LoRaChat users

| # | Do this | Pass looks like |
|---|---|---|
| 8 | Send an SOS from A | Alarm on B and C, with A's position. |
| 9 | Tap "I'm safe" on A | It ends on both. |

## Carried messages

| # | Do this | Pass looks like |
|---|---|---|
| 10 | Turn C's board off. A, next to B, sends a DM to C. Wait 4 minutes | The DM says "carried by 1 phone", not "failed". |
| 11 | Close the app on A. Turn C's board on again and open C's app | C gets the DM within a few minutes (B's phone sends it when it hears C). |
| 12 | Open the app on A, next to B | Within a minute or two the DM shows delivered. |
| 13 | On B, look through all chats | Nothing of A's DM. |

Please write down: phone models, how long tests 1 and 2 took, and the battery B used in an hour.

## Known limits

- B's phone has to keep the app running. An iPhone in a pocket may stop it after a while.
- "LoRa through Sam" means: something came over LoRa through Sam's phone in the last 15 minutes. If his board dies,
  it stays that long. If Sam only passed it on, it names Sam and not the owner of the board.
- Pictures don't cross between Bluetooth and LoRa.
- "heard by N" doesn't count phones on the other side of the bridge.
- "Carried by N" counts phones that took the message. One with the switch off drops it.
- A member of a group can fake positions in a list, as they already could with their own. It can only move
  a pin that already exists, and the pin says who passed it on.
