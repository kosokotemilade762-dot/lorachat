# Internet, and one phone with signal for the whole group

Status: approved · Approved by: Timmy (chat, 2027-01-01: "yes to all") · Date: 2027-01-01
Format: PROTOCOL.md §8 · Decisions: #135, #136

## Part 1. The plain-language page

- **Problem:** LoRa and Bluetooth end at the edge of the festival. A friend at home or running late can't be reached, even when
  somebody in the group has phone signal.
- **What it does:** internet is a third way next to LoRa and Bluetooth. One phone with signal and a board passes messages between the
  internet and LoRa for its group.
- **Success, one number:** you have no signal, Ada has signal and a board, Sam is at home. 50 DMs each way: at least 48 are
  "delivered" within 30 s, and none shows twice.
- **What the user sees:** "On the internet" on a message a relay has; "Delivered" only when the friend's phone has it. The Board tab and the
  top line say whether there is internet. Settings: "Use the internet" and "Help friends without signal", both on. Each group: "Radio only".
  Before the first connection one notice, with "OK" and "Radio only".
- **Must do:** relays and bridges can't read what they aren't a member of. LoRa and Bluetooth work as before without internet.
- **Must never do:** put the public SOS on the internet; send photos or live positions from the internet to LoRa; pour old messages onto LoRa
  when signal comes back; say "delivered" when only a relay has it.

**Done when**

- N1: Both have signal and no board: DMs and group messages arrive, once each.
- N2: A phone was off for 3 h: it gets what it missed when the app opens, with one quiet notification per group.
- N3: Only Ada has signal: a group message from Sam reaches you over LoRa, and yours reaches him.
- N4: The same for a DM, and its receipt. Ada sees nothing of it.
- N5: Three people with signal: one message normally crosses LoRa once.
- N6: Everybody in the group is online: nothing extra goes over LoRa.
- N7: Ada gets signal back after 2 h: nothing older than 2 minutes goes to LoRa.
- N8: A chat at home with 1 message a minute costs at most 1 point of text delivery on LoRa (simulator, 8 layouts).
- N9: Switched off, or "Radio only" for a group: nothing of it goes to a relay.
- N10: A public SOS never goes to a relay. A group SOS does, and crosses to LoRa without waiting.
- N11: Ada walks off: the next DM finds another way, or says it isn't delivered.

## Part 2. The pieces

| Component | Job | May talk to | Must not talk to |
|---|---|---|---|
| `protocol/net_payload.dart` | The sealed text of a note | `frame.dart` | Flutter |
| `crypto/mesh_crypto.dart` | Mailbox names, seal keys | | |
| `net/nostr_event.dart` | Makes a signed event, reads one | `bip340` | the chat |
| `net/relay_socket.dart` (+ `_io`, `_stub`) | One WebSocket. **The only network code** | the relay | everything else |
| `net/relay_pool.dart` | Three relays: connect, subscribe, publish, each event once | `relay_socket` | keys, chats |
| `net/internet_link.dart` | Mailboxes: seals, opens, sends to the right one | pool, cipher | widgets |
| `chat/service/internet.dart` | What goes to the internet, who is online, what crosses | link, store | sockets |
| `link/mesh_bridge.dart` | The LoRa side: wait, cancel, limits (as for Bluetooth) | board | the internet |

Main path: you tap send → `ChatService._queue` → LoRa as before, **and** `_copyToNet` → `InternetLink.send` → three relays.
At home: relay → `InternetLink.notes` → `ChatService._onFrame` → shown once by sender and `msg_id` → DM_ACK the same way back.

| If this fails | User sees | Recovery |
|---|---|---|
| No internet | nothing new; LoRa as before. With no board either: "No board and no internet" | sends again when it is back (10 min) |
| A relay is down or refuses | nothing | the next one of the list takes its place |
| The friend is offline | "On the internet" | they get it within 24 h, else "failed" |
| The bridge leaves | DM goes to everyone again after 2 tries | the next bridge |

## Part 3. Uncertain choices

| # | Choice | Decision |
|---|---|---|
| U1 | A notice before the first connection | yes (Timmy) |
| U2 | One file past the "offline only" check; the promise goes | yes (Timmy: "Remove the no internet promise") |
| U3 | Relays may keep locked copies; chats with a timer stay off | yes (Timmy) |
| U4 | Photos and live positions over the internet | not in this build (Timmy) |
| U5 | When | now: "code till it's finished" (Timmy) |
| U6 | How the app knows who is reachable over the internet | signed ANNOUNCE in the group's mailbox every 5 min (agent) |
| U7 | How LoRa phones learn it | the bridge passes that ANNOUNCE on, every 30 min at most: receivers need no new code (agent) |
| U8 | How a bridge gets a DM it can't read | the sender also puts it in the mailbox of a group both are in, if the first try got no answer. Members then see who writes to whom, as on LoRa (agent) |
| U9 | The door needs new firmware? | no: boards already deliver to one board and count hops (agent) |

## Slices

- [x] I0: public relays tried from GitHub Actions
- [x] I1: rules, format, vectors
- [x] I2: notes and relays, no screen
- [x] I3: DMs and groups, both online; catching up
- [x] I4: notice, switches, status, "Radio only"
- [x] I5: the bridge, groups and DMs
- [x] I6: the door, and the simulator's limit
- [x] I7: help, phone test, reviews

## Limits

- Nobody has signal: this does nothing.
- iPhone with the app closed: internet messages wait until it is opened. Push would need Apple's paid account and a server.
- A bridge uses its owner's battery and data.
- A friend with neither board nor signal gets internet DMs only once their phone has one of them. Group messages come over Bluetooth (§7.8).
- Lost your signal? For up to 6.5 minutes the others think you are online, and group messages don't come over LoRa. "Get the last 5" helps.
- Two groups of boards far apart aren't joined: only people without a board there, or with internet, are reached.
- Strangers can't reach you: both need each other's code, or a group in common.
