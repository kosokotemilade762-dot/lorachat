# Bluetooth mode, slices 1 to 4: phone test

**Tested with simulated phones only. Nothing here has run over real Bluetooth yet.**
Design: `docs/design/bluetooth-phone-mesh.md`. DECISIONS #104 to #107.

You need one Android phone (**A**), one iPhone (**B**), both with this build, and at least one board. For
tests 16 to 19 also a third phone. Put all phones in one group first (Chats → new group, then its QR code):
there is no public chat any more.
Get the app from the pull request's Checks: "Android app" → `lorachat-apk`; "iOS app (unsigned)" →
`LoRaChat-ipa`. No firmware change. Keep both apps open and on screen unless a step says otherwise.

**SOS tests (12 to 15, and 18): only with your own test phones, away from other LoRaChat users.** Any
LoRaChat phone or board in range gets a real alarm, and a board passes it on, so switch off boards you
don't need.

## No boards

| # | Do this | Pass looks like |
|---|---|---|
| 1 | Both: Board → turn on **Bluetooth mode**, allow the permissions | Within 30 s both bars say "Bluetooth mode · 1 phone nearby", and People shows the other person. |
| 2 | Send 50 DMs each way, and one message in the group | All DMs show delivered. Nothing appears twice. |
| 3 | Walk away until the bar no longer says "1 phone nearby". Note the distance. Walk back, then send a DM | While apart you can't write. Within 30 s of coming back they find each other, and the DM is delivered. |
| 4 | Turn Bluetooth off and on in the phone's settings | The Board tab says it is off, then finds the other phone again. |
| 4a | People → **Scan a code** on A, point at **My code** on B | The scanner closes and says "… is verified". Before, nothing happened. |
| 4b | Scan the same code again | It says "… is already in your contacts." |

## One board, on phone A (B stays in Bluetooth mode)

| # | Do this | Pass looks like |
|---|---|---|
| 5 | Turn A's board on and connect to it | A goes back to the board by itself and says "Board connected. Back on LoRa." |
| 6 | With A on its board, send DMs and a group message both ways | All arrive, once each. |
| 7 | In an open chat on A, switch the board off and wait 30 s | A card asks. A does **not** switch by itself. |
| 8 | Tap **Not now**, wait 2 minutes, write a DM | No second question. "Use Bluetooth" stays in the top bar. The DM waits (small arrow). |
| 9 | Tap **Use Bluetooth** in the top bar | The waiting DM is delivered, in the same chat. |
| 10 | Switch the board on, then off again; lock A before 30 s are over | A notification asks. If none comes, write that down: the phone may have paused the app. |

## Location

| # | Do this | Pass looks like |
|---|---|---|
| 11 | Both in Bluetooth mode. A shares live with B and walks around in range. Then A closes the app | A's pin on B moves every 10 to 15 s and says "Updated just now" when tapped. After A closes, the age grows, and after 10 minutes the pin turns grey. |

With a third phone in the group, while A shares only with B in a DM: it must not show A on its map.

## SOS

| # | Do this | Pass looks like |
|---|---|---|
| 12 | Both phones were connected to a board that is now off. **Don't** turn on Bluetooth mode. Send an SOS from A | No question on A. B gets the full alarm with A's position within 30 s. |
| 13 | On A tap "I'm safe" | B's alarm ends. |
| 14 | Send an SOS again, then switch A's board on | A says it goes over LoRa and Bluetooth. B still shows one SOS. |
| 15 | Tap "I'm safe" on A | It ends on B, and on any phone that got it over LoRa. |

## Through another phone (3 phones)

Any third phone (**C**) with this build. All three in Bluetooth mode, boards off, apps open. The walls
of a building help: A and C must **not** reach each other directly.

| # | Do this | Pass looks like |
|---|---|---|
| 16 | Put B in the middle. Walk A and C apart until A and C each say "1 phone nearby" and B says "2 phones nearby" | The counts stay like that for a minute. |
| 17 | Send 10 DMs from A to C and 10 back, and one group message from A | All DMs show delivered, once each. The group message is on B and C. B doesn't see the DMs. |
| 18 | A shares live with C and moves; then A sends an SOS, then "I'm safe" | C's pin moves every 10 to 15 s and B shows no pin before the SOS. The alarm comes on B and C, and ends on both. |
| 19 | Close the app on B. Then open it again, turn Bluetooth mode on, wait for the counts of test 16, and send a DM from A to C | With B closed, A and C are looking for phones and can't send. Within a minute B links both again, and the DM is delivered. |

Please write down: phone models, the distance in test 3, how long linking took in tests 1 and 12, and
the battery used in an hour with the board connected.

Known limits: a phone that never had a board and isn't in Bluetooth mode doesn't hear an SOS. Both
apps must be open or only just in the background. With more than 5 phones in one spot, one may be
left out. A phone further away than one hop gets "I'm safe" only if the phones between are there at
that moment. Missed messages and photos have their own test: `docs/PHASE_HISTORY.md`.
