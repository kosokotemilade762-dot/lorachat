# Bluetooth mode, slice 1: phone test

**Tested with simulated phones only. Nothing here has run over real Bluetooth yet.**
Design: `docs/design/bluetooth-phone-mesh.md`. DECISIONS #104.

You need one Android phone and one iPhone, both with this build, and no board switched on. Get the
app from the pull request's Checks: "Android app" → `lorachat-apk`; "iOS app (unsigned)" →
`LoRaChat-ipa`. Keep both apps open and on screen. No firmware change.

| # | Do this | Pass looks like |
|---|---|---|
| 1 | Both phones: Board → turn on **Bluetooth mode**, allow the permissions | Within 30 s both say "1 phone nearby", also in the bar at the top. |
| 2 | Look at People on both | Each shows the other person. |
| 3 | Send 50 DMs each way | All show delivered. None appears twice. |
| 4 | Send a message in #mesh | It arrives. |
| 5 | Walk away until it says "Looking for LoRaChat phones…". Note the distance | A DM sent just before shows "failed" instead of hanging. |
| 6 | Walk back | They link up by themselves and the failed DM is delivered. |
| 7 | Turn Bluetooth off and on in the phone's settings | The Board tab says Bluetooth is off, then finds the other phone again. |
| 8 | On a phone that was paired with a board, switch the board on | It goes back to the board by itself and the chat is still there. The other phone drops to "Looking…" (slice 2 fixes that). |
| 9 | With 2 Android phones, or 2 iPhones, repeat 1 to 3 | Same. |

Don't use a real SOS for this test. If the board comes back while an SOS from Bluetooth mode is on, the
phones nearby don't get your "I'm safe" (slice 3 fixes that), so tell them yourself.

Please write down: phone models, distance in test 5, and how long linking took in test 1.

Not in this slice: asking before switching, relaying, SOS without turning the mode on, pictures, and
use with the phone locked.
