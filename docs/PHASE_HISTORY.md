# Missed messages, no public chat, photos: phone test

**Tested with simulated phones and boards only. Nothing here has run on real phones or boards yet.**
Design: `docs/design/missed-messages.md`. DECISIONS #123 to #133.

**First:** tests 1 to 6 of `docs/PHASE_BLUETOOTH.md`. Everything about phones here needs those to pass.

You need an Android phone (**A**) and an iPhone (**B**) with this build, and a board each. Get the app from the last pull
request's Checks: "Android app" → `lorachat-apk`; "iOS app (unsigned)" → `LoRaChat-ipa`. Install it **over** the old app, so
your chats stay. Both phones in one group (with a password), and you have written to each other. Apps open and on screen,
unless a step says otherwise. Only tests 13 to 15 need three boards with firmware **0.8.0**.

**Test 2 sends a real SOS alarm** to every LoRaChat phone and board in range. Do it away from other users.

## No public chat

| # | Do this | Pass looks like |
|---|---|---|
| 1 | Open the app after the update. Look through Chats, New message and Settings | Your chats and photos are still there. No #mesh chat anywhere. |
| 2 | Send an SOS from A. On B tap **Message** in the alarm. Then "I'm safe" on A | B gets the full alarm, Message opens a DM to A, and "I'm safe" ends the alarm. |
| 3 | Make a group without a password | The app asks for a password or an invite. |

## Missed messages over Bluetooth (2 phones)

"Away" for B: turn Bluetooth off in B's phone settings.

| # | Do this | Pass looks like |
|---|---|---|
| 4 | B away. A sends 10 messages in the group, one of them **Urgent**, then deletes one on A. B's Bluetooth on | Within 30 s of linking, B has 9, in order, each marked as coming from A's phone. One quiet notification, no urgent alarm. The deleted one isn't there. |
| 5 | Do it again with 30 messages | All 30 within 30 s, none twice. **Note the time.** |
| 6 | Turn on disappearing messages in the group. B away, A sends 2, B back | Those 2 don't come. Turn it off again. |
| 7 | A third phone, or B after leaving the group: scan the group's invite next to A | It gets the group's last 6 hours. |

## Photos (2 phones, 2 m apart)

| # | Do this | Pass looks like |
|---|---|---|
| 8 | A: DM to B → picture button → a photo → **Send photo**. Do it 5 times, then 5 times from B to A | The photo loads by itself and is sharp. All 10 arrive, each within 30 s. **Write down the seconds under each photo.** |
| 9 | Send a photo, and a text right after it | The text arrives while the photo is still loading. |
| 10 | Send a photo and walk away before it is done. Come back | It says "Waiting for … to be close" with a percentage, then goes on from there. |
| 11 | On B: tap the photo, then the chat's delete on that message | It opens full screen and zooms. Deleting removes it. |
| 12 | Open the group | No picture button. |

## Over LoRa (3 boards on 0.8.0)

The phones must be **out of Bluetooth range of each other** (100 m or more, or different buildings) but in LoRa range. Close
together they simply use Bluetooth, and these tests prove nothing. Board **C** stands between A and B, without a phone.

| # | Do this | Pass looks like |
|---|---|---|
| 13 | Board B off. A sends B a DM and waits for "failed". Board A off, then board B on, phone B connected | The DM arrives through C within about 2 minutes. |
| 14 | Board A on again | A's message changes from "failed" to "delivered". |
| 15 | Board B off for **at least 15 minutes**; A sends 5 group messages in that time. Board B on, wait until it has heard somebody (A sends one more message), open the group on B, tap **Get the last 5** | The 5 come within about a minute, marked "Passed on by A". |
| 16 | A sends B a photo | B gets only the tiny preview, on a tap. The photo follows when you meet. |

If 13 fails: C's USB console, `stats`, shows a line "relay cache" with how many it kept and sent.

**Success numbers:** test 5, all 30 within 30 s; test 8, all 10 photos within 30 s each.

Please write down: phone models, the times in tests 5 and 8, and anything that looked odd on the screen.

Known limits: a phone gives you at most 60 messages per group. A photo that stalls three times in a row while linked waits
until the phones link again. The line for "Get the last 5" only shows once you hear
somebody again after 10 quiet minutes, and works once per 10 minutes. With many people close together, asking over LoRa costs a little
delivery for everyone.
